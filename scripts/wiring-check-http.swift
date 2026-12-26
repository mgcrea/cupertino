import Foundation

// The file I/O, its modes and the Codex TOML splice are swift-mcp-kit's, built by `make
// kit-wiring-module` with testing on, so the scanner's spans and the swap can be checked.
@testable import MCPKitWiring

/// Tokens in memory: a check that reached the login Keychain would leave items
/// behind in the real one.
final class MemoryTokenVault: TokenVault, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: String] = [:]

  /// Which clients hold a token, for "nothing was minted" checks.
  var holders: Set<String> { lock.withLock { Set(items.keys) } }

  func read(_ client: String) throws -> String? { lock.withLock { items[client] } }
  func write(_ client: String, _ token: String) throws { lock.withLock { items[client] = token } }
  func delete(_ client: String) throws { _ = lock.withLock { items.removeValue(forKey: client) } }
  func all() throws -> [String: String] { lock.withLock { items } }
}

/// Wiring a client over HTTP, through `ClientWiring` itself.
///
/// Everything above this drives `ClientWiringMerge` with fixtures; these drive
/// the policy on top of it — which client gets which transport, when a token is
/// written and when it is revoked — against config files in a scratch home.
extension WiringCheck {
  static let scratchHome = FileManager.default.temporaryDirectory
    .appendingPathComponent("wiring-check-home-\(UUID().uuidString)")
  static let vault = MemoryTokenVault()
  nonisolated(unsafe) static var port = 8830

  /// Points every path `ClientWiring` writes at the scratch home, and its
  /// tokens at memory, before anything reads them. Refuses to go on if any
  /// client's config still resolves outside the scratch home.
  static func isolateClientWiring() {
    ClientWiring.home = scratchHome
    ClientWiring.tokens = HTTPTokens(vault: vault)
    ClientWiring.httpPort = { port }
    let paths = ClientWiring.clients.map(\.wiring.path) + [ClientWiring.claudeCodeConfig]
    guard paths.allSatisfy({ $0.path.hasPrefix(scratchHome.path + "/") }) else {
      print("FAIL a client config resolves outside \(scratchHome.path); stopping before any write")
      exit(1)
    }
  }

  static func client(_ id: String) -> ClientWiring.Client {
    ClientWiring.clients.first { $0.id == id }!
  }

  /// A clean slate: no config, no token, no login item, every surface on.
  static func reset() {
    try? FileManager.default.removeItem(at: scratchHome)
    try? FileManager.default.createDirectory(at: scratchHome, withIntermediateDirectories: true)
    for holder in vault.holders { try? vault.delete(holder) }
    ClientWiring.tokens = HTTPTokens(vault: vault)
    port = 8830
    SurfaceSettings.off = []
    LoginItem.isEnabled = false
    LoginItem.requests = []
    LoginItem.failure = nil
    InstallLocation.current = .applications(URL(fileURLWithPath: "/Applications/Cupertino.app"))
    loggedLines = []
  }

  static func mode(_ url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)??
      .intValue
  }

  static func place(_ text: String, at url: URL, mode: Int = 0o644) {
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? text.write(to: url, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
  }

  static func servers(of client: ClientWiring.Client) -> [String: Any] {
    (try? ClientWiring.read(client))??.servers ?? [:]
  }

  static func token(_ id: String) -> String { (try? ClientWiring.tokens.token(for: id)) ?? "" }

  static func url(_ surface: String, port: Int = 8830) -> String {
    "http://127.0.0.1:\(port)/s/\(surface)"
  }

  /// Whether every surface switched on is an HTTP entry at `port` carrying
  /// `token`, in the JSON shape or Codex's.
  static func allHTTP(_ servers: [String: Any], token: String, port: Int = 8830) -> Bool {
    SurfaceSettings.enabledSurfaces.allSatisfy { surface in
      guard let entry = servers["cupertino-\(surface.id)"] as? [String: Any] else { return false }
      let headers = (entry["headers"] ?? entry["http_headers"]) as? [String: Any]
      return entry["command"] == nil && entry["url"] as? String == url(surface.id, port: port)
        && headers?["Authorization"] as? String == "Bearer \(token)"
    }
  }

  static func allBridge(_ servers: [String: Any]) -> Bool {
    SurfaceSettings.enabledSurfaces.allSatisfy { surface in
      let entry = servers["cupertino-\(surface.id)"] as? [String: Any]
      return entry?["command"] as? String == ClientWiring.bridgePath && entry?["url"] == nil
    }
  }

  /// Bridge entries for every surface switched on, as an older Cupertino wrote
  /// them, under `rootKey` beside somebody else's server.
  static func bridgeConfig(rootKey: String = "mcpServers", leaving: Set<String> = []) -> String {
    var servers: [String: Any] = ["other": npx]
    for surface in SurfaceSettings.enabledSurfaces where !leaving.contains(surface.id) {
      servers["cupertino-\(surface.id)"] = ClientWiring.entry(for: surface, client: "x")
    }
    let data = try! JSONSerialization.data(
      withJSONObject: [rootKey: servers], options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
  }

  /// The lines `new` adds to `original`, when that is all it does: one
  /// contiguous run, nothing removed or changed. Nil otherwise.
  static func oneAddedHunk(_ original: String, _ new: String) -> [Substring]? {
    let a = original.split(separator: "\n", omittingEmptySubsequences: false)
    let b = new.split(separator: "\n", omittingEmptySubsequences: false)
    var prefix = 0
    while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < a.count - prefix, suffix < b.count - prefix,
      a[a.count - 1 - suffix] == b[b.count - 1 - suffix]
    {
      suffix += 1
    }
    guard prefix + suffix == a.count, b.count > a.count else { return nil }
    return Array(b[prefix..<(b.count - suffix)])
  }

  static func httpChecks() {
    isolateClientWiring()
    defer { try? FileManager.default.removeItem(at: scratchHome) }
    httpClientIsWiredOverHTTP()
    bridgeEntriesOnAnHTTPClientAreOldTransport()
    bridgeClientStaysBridge()
    codexIsWiredWithOneAddedHunk()
    portChangeIsStale()
    tokenChangeIsStale()
    unwireRevokes()
    resetTokenRewrites()
    projectScopeNeverGetsAToken()
    localScopeIsHTTP()
    autoRewireNeverSwitches()
    isOursClaimsOnlyOurs()
    aTokenIsNeverWorldReadable()
    notServingIsNotGreen()
    launchAtLoginOnlyOnASwitch()
    aRowFlippedToTheBridge()
    codexSwitchesFromTheBridge()
  }

  /// The same row with another transport, as a change to the table would leave it.
  static func flipped(_ row: ClientWiring.Client, to transport: ClientWiringMerge.Transport)
    -> ClientWiring.Client
  {
    ClientWiring.Client(
      id: row.id, displayName: row.displayName, symbol: row.symbol, bundleID: row.bundleID,
      evidence: row.evidence, wiring: row.wiring, transport: transport)
  }

  /// Launch at login is asked for when a write moves a scope onto HTTP, never
  /// again by an Update of one already there: somebody who turned it off in
  /// General must not have it turned back on by every Update.
  static func launchAtLoginOnlyOnASwitch() {
    print("\nlaunch at login only when the transport changes")
    reset()
    let cursor = client("cursor")
    _ = try? ClientWiring.configure(cursor)
    check("a first HTTP wire asks for launch at login", LoginItem.requests == [true])
    LoginItem.isEnabled = false
    LoginItem.requests = []
    _ = try? ClientWiring.configure(cursor)
    check(
      "an Update of a client already on HTTP does not ask again",
      LoginItem.requests.isEmpty && allHTTP(servers(of: cursor), token: token("cursor")))

    reset()
    place(bridgeConfig(), at: cursor.wiring.path)
    _ = try? ClientWiring.switchToHTTP(cursor)
    check("Switch to HTTP from the bridge asks for it", LoginItem.requests == [true])

    reset()
    let folder = scratchHome.appendingPathComponent("Projects/app")
    _ = try? ClientWiring.configureLocal(folder)
    check("a folder's first HTTP wire asks for it", LoginItem.requests == [true])
    LoginItem.isEnabled = false
    LoginItem.requests = []
    _ = try? ClientWiring.configureLocal(folder)
    check("and its Update, already on HTTP, does not", LoginItem.requests.isEmpty)
  }

  /// A row moved from `.http` to `.bridge` in the table: nothing automatic
  /// switches a client the person switched, nor signs it out. Update is what
  /// rewrites it with the bridge, and revokes the token once nothing holds it.
  static func aRowFlippedToTheBridge() {
    print("\na row flipped to the bridge")
    reset()
    let cursor = client("cursor")
    _ = try? ClientWiring.switchToHTTP(cursor)
    let old = token("cursor")
    let bridgeRow = flipped(cursor, to: .bridge)
    var ended: [String] = []
    ClientWiring.endSessions = { ended.append($0) }
    defer { ClientWiring.endSessions = { _ in } }

    ClientWiring.rewire(bridgeRow, because: "a check")
    check(
      "the automatic rewire leaves its HTTP entries as they are",
      allHTTP(servers(of: cursor), token: old))
    check(
      "and its token live, with no session ended",
      ClientWiring.tokens.client(for: old) == "cursor" && ended.isEmpty)
    let status = ClientWiring.status(of: bridgeRow)
    check(
      "the pane reads them stale, with Update to rewrite them",
      {
        if case .stale = status { return true }
        return false
      }() && status.summary.contains("HTTP"))

    _ = try? ClientWiring.configure(bridgeRow)
    check("Update rewrites them with the bridge", allBridge(servers(of: cursor)))
    check(
      "and revokes the token now nothing holds it, ending its sessions",
      ClientWiring.tokens.client(for: old) == nil && ended == ["cursor"])
    check("and it reads configured", ClientWiring.status(of: bridgeRow) == .configured)

    // Unwire of the flipped row signs it out too.
    reset()
    _ = try? ClientWiring.switchToHTTP(cursor)
    let again = token("cursor")
    _ = try? ClientWiring.unwire(bridgeRow)
    check(
      "Unwire of a flipped row revokes the token its HTTP entries held",
      ClientWiring.tokens.client(for: again) == nil
        && !servers(of: cursor).values.contains { ClientWiringMerge.isOurs($0) })
  }

  /// Codex wired with the bridge, then switched: each bridge table is
  /// replaced by an HTTP one in place, and everything that is not ours stays
  /// byte for byte, which the unwire back to the original proves.
  static func codexSwitchesFromTheBridge() {
    print("\ncodex bridge to http")
    reset()
    let codex = client("codex")
    place(codexConfig, at: codex.wiring.path)
    _ = try? ClientWiring.configure(flipped(codex, to: .bridge))
    check(
      "the fixture is wired with the bridge first, and reads the old way",
      allBridge(servers(of: codex)) && ClientWiring.status(of: codex) == .oldTransport)
    _ = try? ClientWiring.switchToHTTP(codex)
    let switched = (try? String(contentsOf: codex.wiring.path, encoding: .utf8)) ?? ""
    check(
      "Switch to HTTP replaces every bridge table with an HTTP one",
      allHTTP(servers(of: codex), token: token("codex"))
        && !switched.contains(ClientWiringMerge.bridgeSuffix))
    check("it reads back as configured", ClientWiring.status(of: codex) == .configured)
    check("the file is 0600", mode(codex.wiring.path) == 0o600)
    _ = try? ClientWiring.unwire(codex)
    check(
      "and everything not ours is the original, byte for byte",
      (try? String(contentsOf: codex.wiring.path, encoding: .utf8)) == codexConfig)
  }

  /// While the listener cannot bind its port, an HTTP-wired client reaches
  /// nothing, so it must not read green; a bridge client is unaffected.
  static func notServingIsNotGreen() {
    print("\nan http client is not green while the listener is down")
    reset()
    let cursor = client("cursor")
    _ = try? ClientWiring.switchToHTTP(cursor)
    let desktop = client("claude-desktop")
    _ = try? ClientWiring.configure(desktop)
    let warning = "HTTP endpoint not listening on 127.0.0.1:8830: Address already in use."
    ClientWiring.httpNotServing = { warning }
    defer { ClientWiring.httpNotServing = { nil } }
    let status = ClientWiring.status(of: cursor)
    check("an HTTP client reads the listener's warning", status == .notServing(warning))
    check("in the warning's own words", status.summary == warning)
    check("a bridge client still reads configured", ClientWiring.status(of: desktop) == .configured)
    ClientWiring.httpNotServing = { nil }
    check("and once it serves, configured again", ClientWiring.status(of: cursor) == .configured)
  }

  // MARK: - HTTP wiring

  static func httpClientIsWiredOverHTTP() {
    print("\nhttp client wired over http")
    reset()
    let claude = client("claude-code")
    let config = ClientWiring.claudeCodeConfig
    place(#"{"numStartups": 41, "mcpServers": {"other": {"command": "npx"}}}"#, at: config)

    let outcome = try? ClientWiring.switchToHTTP(claude)
    check("Switch to HTTP writes", outcome?.backup != nil)
    let written = servers(of: claude)
    check(
      "every surface switched on is type, url and headers",
      SurfaceSettings.enabledSurfaces.allSatisfy {
        (written["cupertino-\($0.id)"] as? [String: Any])?["type"] as? String == "http"
      } && allHTTP(written, token: token("claude-code")))
    check("somebody else's server survives", written["other"] != nil)
    check(
      "the rest of the file survives",
      (try? WiringFile.readJSON(config))?["numStartups"] as? Int == 41)
    check("the file is mode 0600, though it was 0644", mode(config) == 0o600)
    check(
      "and so is its backup, which a later write fills with a token",
      mode(config.appendingPathExtension("cupertino-backup")) == 0o600)
    check("it reads back as configured", ClientWiring.status(of: claude) == .configured)
    check("it turned on launch at login", LoginItem.requests == [true])

    // VS Code keeps its servers under `servers`, and takes the same shape.
    let vscode = client("vscode")
    _ = try? ClientWiring.switchToHTTP(vscode)
    check(
      "VS Code gets the same shape under servers",
      allHTTP(servers(of: vscode), token: token("vscode")))
    check("with a token of its own", token("vscode") != token("claude-code"))
    check(
      "a fresh config it created is 0600 too", mode(vscode.wiring.path) == 0o600)

    // A client nobody wired gets HTTP from Configure as well: there is nothing
    // to migrate, so nothing is switched behind anybody's back.
    let cursor = client("cursor")
    _ = try? ClientWiring.configure(cursor)
    check(
      "Configure on a fresh HTTP client writes HTTP",
      allHTTP(servers(of: cursor), token: token("cursor")))

    // Antigravity CLI keeps its servers under `mcpServers` in
    // `~/.gemini/config/mcp_config.json` and takes the same JSON HTTP shape.
    let antigravity = client("antigravity")
    _ = try? ClientWiring.configure(antigravity)
    check(
      "Antigravity CLI gets HTTP under mcpServers",
      allHTTP(servers(of: antigravity), token: token("antigravity")))
    check("with a token of its own", token("antigravity") != token("cursor"))
    check("and a fresh config is 0600 too", mode(antigravity.wiring.path) == 0o600)

    // Launch at login is asked for, never required: a refusal is a log line.
    reset()
    LoginItem.failure = "Operation not permitted"
    let refused = try? ClientWiring.switchToHTTP(client("cursor"))
    check("a launch-at-login refusal does not fail the switch", refused != nil)
    check(
      "and is logged",
      loggedLines.contains { $0.hasPrefix("error:") && $0.contains("Operation not permitted") })

    reset()
    InstallLocation.current = .elsewhere(URL(fileURLWithPath: "/Users/x/Downloads/Cupertino.app"))
    _ = try? ClientWiring.switchToHTTP(client("cursor"))
    check("a copy outside Applications registers no login item", LoginItem.requests.isEmpty)
  }

  static func bridgeEntriesOnAnHTTPClientAreOldTransport() {
    print("\nbridge entries on an http client are oldTransport")
    reset()
    let cursor = client("cursor")
    place(bridgeConfig(), at: cursor.wiring.path)
    let status = ClientWiring.status(of: cursor)
    check("reads as oldTransport", status == .oldTransport)
    check(
      "with the brief's sentence",
      status.summary
        == "Wired the old way, with a bridge per server. Switch to HTTP to drop them.")
    check("reading it minted no token", vault.holders.isEmpty)

    // Wired for fewer surfaces than are on: still the old way first, since
    // Switch to HTTP finishes both.
    reset()
    place(bridgeConfig(leaving: ["maps"]), at: cursor.wiring.path)
    check(
      "an incomplete bridge config is oldTransport too",
      ClientWiring.status(of: cursor) == .oldTransport)

    _ = try? ClientWiring.switchToHTTP(cursor)
    let switched = servers(of: cursor)
    check("Switch to HTTP rewrites it", allHTTP(switched, token: token("cursor")))
    check(
      "no bridge entry is left",
      !switched.values.contains {
        ($0 as? [String: Any])?["command"] as? String == ClientWiring.bridgePath
      })
    check("and it is configured", ClientWiring.status(of: cursor) == .configured)
  }

  static func bridgeClientStaysBridge() {
    print("\nbridge client stays bridge")
    reset()
    let desktop = client("claude-desktop")
    _ = try? ClientWiring.configure(desktop)
    let written = servers(of: desktop)
    check("Claude Desktop is written with command", allBridge(written))
    check("and reads as configured", ClientWiring.status(of: desktop) == .configured)
    check("no token minted for it", vault.holders.isEmpty)
    check("no login item asked for", LoginItem.requests.isEmpty)
    check(
      "Switch to HTTP refuses a bridge-only client",
      (try? ClientWiring.switchToHTTP(desktop)) == nil && allBridge(servers(of: desktop)))
    for id in ["lm-studio", "windsurf"] {
      check("\(id) stays on the bridge", client(id).transport == .bridge)
    }
    for id in ["claude-code", "vscode", "cursor", "codex", "antigravity"] {
      check("\(id) is an HTTP client", client(id).transport == .http)
    }
  }

  static func codexIsWiredWithOneAddedHunk() {
    print("\ncodex toml")
    reset()
    let codex = client("codex")
    place(codexConfig, at: codex.wiring.path)
    _ = try? ClientWiring.switchToHTTP(codex)
    let after = (try? String(contentsOf: codex.wiring.path, encoding: .utf8)) ?? ""
    let added = oneAddedHunk(codexConfig, after)
    check("the diff against the original is one hunk, pure addition", added != nil)
    let block = added?.joined(separator: "\n") ?? ""
    check(
      "with url",
      block.contains("url = \"\(url("mail"))\""))
    check(
      "and http_headers",
      block.contains("http_headers = { Authorization = \"Bearer \(token("codex"))\" }"))
    check("and no command or type", !block.contains("command =") && !block.contains("type ="))
    check("it reads back as configured", ClientWiring.status(of: codex) == .configured)
    check("the file is 0600, though it was 0644", mode(codex.wiring.path) == 0o600)

    // An unwire gives back the original bytes.
    _ = try? ClientWiring.unwire(codex)
    check(
      "and unwiring gives back the original",
      (try? String(contentsOf: codex.wiring.path, encoding: .utf8)) == codexConfig)
  }

  // MARK: - Changes that make HTTP entries stale

  static func portChangeIsStale() {
    print("\nport change is stale")
    reset()
    let claude = client("claude-code")
    _ = try? ClientWiring.switchToHTTP(claude)
    port = 8840
    let status = ClientWiring.status(of: claude)
    check(
      "an entry on 8830 with the setting at 8840 is stale",
      {
        if case .stale = status { return true }
        return false
      }())
    check("and says which port", status.summary.contains("8830"))
    check(
      "every row says so",
      ClientWiring.entryState(of: servers(of: claude), key: "cupertino-mail", client: claude)
        == .stale("port 8830"))

    // An automatic pass keeps HTTP entries HTTP, at the new port.
    ClientWiring.rewire(claude, because: "a check")
    check(
      "the automatic rewrite moves them to the new port",
      allHTTP(servers(of: claude), token: token("claude-code"), port: 8840))
    check("and it is configured again", ClientWiring.status(of: claude) == .configured)
    check("without asking for a login item again", LoginItem.requests == [true])

    // Another build's port with a token this copy never issued is that build's
    // wiring (a Debug build beside the release), and an automatic pass leaves it.
    reset()
    let cursor = client("cursor")
    var theirs: [String: Any] = [:]
    for surface in SurfaceSettings.enabledSurfaces {
      theirs["cupertino-\(surface.id)"] = ClientWiring.httpEntry(
        for: surface, token: String(repeating: "d", count: 64), port: 8831)
    }
    try? ClientWiringMerge.write(
      ["mcpServers": theirs], to: cursor.wiring.path, backupSuffix: "cupertino-backup")
    ClientWiring.rewire(cursor, because: "a check")
    check(
      "another build's entries are left alone",
      allHTTP(servers(of: cursor), token: String(repeating: "d", count: 64), port: 8831))
  }

  static func tokenChangeIsStale() {
    print("\ntoken change is stale")
    reset()
    let cursor = client("cursor")
    _ = try? ClientWiring.switchToHTTP(cursor)
    let old = token("cursor")
    try? ClientWiring.tokens.revoke("cursor")
    let status = ClientWiring.status(of: cursor)
    check(
      "an entry whose token is not the client's is stale",
      {
        if case .stale = status { return true }
        return false
      }())
    check("and the sentence never quotes the token", !status.summary.contains(old))

    // Somebody else's token under our URL reads the same.
    reset()
    var forged: [String: Any] = [:]
    for surface in SurfaceSettings.enabledSurfaces {
      forged["cupertino-\(surface.id)"] = ClientWiring.httpEntry(
        for: surface, token: String(repeating: "0", count: 64), port: 8830)
    }
    try? ClientWiringMerge.write(
      ["mcpServers": forged], to: cursor.wiring.path, backupSuffix: "cupertino-backup")
    let forgedStatus = ClientWiring.status(of: cursor)
    check(
      "a token nobody issued is stale",
      {
        if case .stale = forgedStatus { return true }
        return false
      }())

    // The automatic pass rewrites it with the client's own token.
    ClientWiring.rewire(cursor, because: "a check")
    check(
      "and the automatic rewrite gives it the client's token",
      allHTTP(servers(of: cursor), token: token("cursor")))
  }

  // MARK: - Unwiring, folders and silent rewrites

  static func unwireRevokes() {
    print("\nunwire revokes")
    reset()
    let cursor = client("cursor")
    _ = try? ClientWiring.switchToHTTP(cursor)
    let old = token("cursor")
    check("the token is live before", ClientWiring.tokens.client(for: old) == "cursor")
    var ended: [String] = []
    ClientWiring.endSessions = { ended.append($0) }
    defer { ClientWiring.endSessions = { _ in } }
    _ = try? ClientWiring.unwire(cursor)
    check(
      "after unwire the entries are gone",
      !servers(of: cursor).values.contains { ClientWiringMerge.isOurs($0) })
    check("and the token is revoked", ClientWiring.tokens.client(for: old) == nil)
    check("and its live HTTP sessions are ended", ended == ["cursor"])

    // A removal that fails leaves the token: the entries holding it are still
    // in the file.
    reset()
    _ = try? ClientWiring.switchToHTTP(cursor)
    let kept = token("cursor")
    place("{ not json", at: cursor.wiring.path)
    check("an unreadable config refuses the unwire", (try? ClientWiring.unwire(cursor)) == nil)
    check("and keeps the token", ClientWiring.tokens.client(for: kept) == "cursor")
    check("and ends no session", ended == ["cursor"])

    // Claude Code's token is also the one its folders carry. Removing the
    // user-scope entries leaves the folders working.
    reset()
    let claude = client("claude-code")
    _ = try? ClientWiring.switchToHTTP(claude)
    _ = try? ClientWiring.configureLocal(scratchHome.appendingPathComponent("Projects/app"))
    let shared = token("claude-code")
    _ = try? ClientWiring.unwire(claude)
    check(
      "a token a folder still carries is kept",
      ClientWiring.tokens.client(for: shared) == "claude-code" && ended == ["cursor"])
    // The folder's own button, and nothing after it: with no user-scope entry
    // left, the pane has disabled the client's Remove.
    _ = try? ClientWiring.unwire(
      folder: scratchHome.appendingPathComponent("Projects/app"), scope: .local)
    check(
      "and revoked once nothing carries it, its sessions ended",
      ClientWiring.tokens.client(for: shared) == nil && ended == ["cursor", "claude-code"])

    // The other order: the user scope still holds the token when a folder goes.
    reset()
    _ = try? ClientWiring.switchToHTTP(claude)
    _ = try? ClientWiring.configureLocal(scratchHome.appendingPathComponent("Projects/app"))
    let stillWired = token("claude-code")
    _ = try? ClientWiring.unwire(
      folder: scratchHome.appendingPathComponent("Projects/app"), scope: .local)
    check(
      "unwiring a folder keeps a token the user scope still carries",
      ClientWiring.tokens.client(for: stillWired) == "claude-code"
        && ended == ["cursor", "claude-code"])

    // A bridge client has no token to revoke, and unwiring it mints none.
    reset()
    let desktop = client("claude-desktop")
    _ = try? ClientWiring.configure(desktop)
    _ = try? ClientWiring.unwire(desktop)
    check("unwiring a bridge client touches no token", vault.holders.isEmpty)
  }

  /// Reset token signs a client out and back in at once: a bare revoke would
  /// be undone by the next automatic rewire, which mints a token for a client
  /// that has none.
  static func resetTokenRewrites() {
    print("\nreset token rewrites")
    reset()
    let cursor = client("cursor")
    _ = try? ClientWiring.switchToHTTP(cursor)
    let old = token("cursor")
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o644], ofItemAtPath: cursor.wiring.path.path)
    var ended: [String] = []
    ClientWiring.endSessions = { ended.append($0) }
    defer { ClientWiring.endSessions = { _ in } }
    let outcome = try? ClientWiring.resetToken(cursor)
    let new = token("cursor")
    check("its live HTTP sessions are ended", ended == ["cursor"])
    check("Reset token writes", outcome?.backup != nil)
    check("the old token maps to nobody", ClientWiring.tokens.client(for: old) == nil)
    check("a new one is minted", !new.isEmpty && new != old)
    check("the config holds the new token", allHTTP(servers(of: cursor), token: new))
    check("the file is 0600, though it was 0644", mode(cursor.wiring.path) == 0o600)
    check("it reads back as configured", ClientWiring.status(of: cursor) == .configured)

    // Codex's TOML takes the same rewrite.
    reset()
    let codex = client("codex")
    _ = try? ClientWiring.switchToHTTP(codex)
    let codexOld = token("codex")
    _ = try? ClientWiring.resetToken(codex)
    check(
      "Codex's entries hold its new token",
      token("codex") != codexOld && allHTTP(servers(of: codex), token: token("codex")))
    check("and its file is 0600", mode(codex.wiring.path) == 0o600)

    // Claude Code's folders carry the same token, so they are rewritten too,
    // or Reset would sign them out with nothing to say so but a stale card.
    reset()
    let claude = client("claude-code")
    let folder = scratchHome.appendingPathComponent("Projects/app")
    _ = try? ClientWiring.switchToHTTP(claude)
    _ = try? ClientWiring.configureLocal(folder)
    let shared = token("claude-code")
    _ = try? ClientWiring.resetToken(claude)
    let root = (try? WiringFile.readJSON(ClientWiring.claudeCodeConfig)) ?? [:]
    let local = ClientWiringMerge.localScopeServers(in: root, folder: folder.path) ?? [:]
    check(
      "Claude Code's folder carries the new token",
      token("claude-code") != shared && allHTTP(local, token: token("claude-code"))
        && allHTTP(servers(of: claude), token: token("claude-code")))
    let backup = URL(fileURLWithPath: ClientWiring.claudeCodeConfig.path + ".cupertino-backup")
    let before = (try? WiringFile.readJSON(backup)) ?? [:]
    check(
      "in one write, so the backup is the file from before the reset",
      allHTTP(before["mcpServers"] as? [String: Any] ?? [:], token: shared)
        && allHTTP(
          ClientWiringMerge.localScopeServers(in: before, folder: folder.path) ?? [:],
          token: shared)
    )

    // Only a client whose entries are HTTP: one still on the bridge has no
    // token to reset, and pressing it must not switch it.
    reset()
    place(bridgeConfig(), at: cursor.wiring.path)
    check(
      "a client wired with the bridge refuses Reset",
      (try? ClientWiring.resetToken(cursor)) == nil)
    check("and stays on the bridge", allBridge(servers(of: cursor)))
    check("with no token minted", vault.holders.isEmpty)
    check("and no session is ended for it", ended == ["cursor", "codex", "claude-code"])
  }

  static func projectScopeNeverGetsAToken() {
    print("\nproject scope never gets a token")
    reset()
    let folder = scratchHome.appendingPathComponent("Projects/repo")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = try? ClientWiring.configureProject(folder)
    let file = ClientWiring.projectConfig(in: folder)
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let written = (try? WiringFile.readJSON(file))?["mcpServers"] as? [String: Any] ?? [:]
    check("configureProject writes command entries", allBridge(written))
    check(
      "and no Authorization anywhere in the file",
      !text.isEmpty && !text.contains("Authorization") && !text.contains("Bearer"))
    check("no token was minted for it", vault.holders.isEmpty)
    check(
      "it reads back as configured",
      ClientWiring.projectStatus(folder, scope: .project) == .configured)
  }

  static func localScopeIsHTTP() {
    print("\nlocal scope is http")
    reset()
    let folder = scratchHome.appendingPathComponent("Projects/app")
    let config = ClientWiring.claudeCodeConfig
    place(#"{"numStartups": 41, "projects": {"/elsewhere": {"history": []}}}"#, at: config)
    _ = try? ClientWiring.configureLocal(folder)
    let root = (try? WiringFile.readJSON(config)) ?? [:]
    let local = ClientWiringMerge.localScopeServers(in: root, folder: folder.path) ?? [:]
    check(
      "configureLocal writes HTTP entries under projects[dir].mcpServers",
      allHTTP(local, token: token("claude-code")))
    check("with the claude-code token", vault.holders == ["claude-code"])
    check(
      "the other folder is untouched", (root["projects"] as? [String: Any])?["/elsewhere"] != nil)
    check("in a 0600 file, though it was 0644", mode(config) == 0o600)
    check(
      "it reads back as configured",
      ClientWiring.projectStatus(folder, scope: .local) == .configured)

    // A folder wired the old way says so, and its Update moves it.
    reset()
    let old = scratchHome.appendingPathComponent("Projects/old")
    var bridge: [String: Any] = [:]
    for surface in SurfaceSettings.enabledSurfaces {
      bridge["cupertino-\(surface.id)"] = ClientWiring.entry(for: surface, client: "claude-code")
    }
    try? ClientWiringMerge.write(
      ["projects": [old.path: ["mcpServers": bridge]]], to: config,
      backupSuffix: "cupertino-backup")
    check(
      "a bridge-wired folder is oldTransport",
      ClientWiring.projectStatus(old, scope: .local) == .oldTransport)
  }

  static func autoRewireNeverSwitches() {
    print("\nauto-rewire never switches")
    reset()
    let cursor = client("cursor")
    place(bridgeConfig(leaving: ["maps"]), at: cursor.wiring.path)
    ClientWiring.rewire(cursor, because: "a check")
    let after = servers(of: cursor)
    check("the automatic rewrite leaves bridge entries in place", allBridge(after))
    check("and adds the missing surface as a bridge", after["cupertino-maps"] != nil)
    check("no token minted", vault.holders.isEmpty)
    check("no login item asked for", LoginItem.requests.isEmpty)
    check("still the old way", ClientWiring.status(of: cursor) == .oldTransport)

    // The Update button is not the switch either.
    reset()
    place(bridgeConfig(leaving: ["maps"]), at: cursor.wiring.path)
    _ = try? ClientWiring.configure(cursor)
    check("Update on an old-way client keeps the bridge", allBridge(servers(of: cursor)))
    check("and mints nothing", vault.holders.isEmpty)

    // An HTTP client stays HTTP through the same pass.
    reset()
    _ = try? ClientWiring.switchToHTTP(cursor)
    SurfaceSettings.off = ["maps"]
    _ = try? ClientWiring.switchToHTTP(cursor)
    SurfaceSettings.off = []
    ClientWiring.rewire(cursor, because: "a check")
    check(
      "a surface switched on reaches an HTTP client as HTTP",
      allHTTP(servers(of: cursor), token: token("cursor")))

    // And a client nobody wired is still left alone.
    reset()
    ClientWiring.rewire(client("vscode"), because: "a check")
    check(
      "a client with nothing of ours is not wired",
      !FileManager.default.fileExists(atPath: client("vscode").wiring.path.path))
  }

  static func isOursClaimsOnlyOurs() {
    print("\nisOurs claims only ours")
    func http(_ url: String) -> [String: Any] {
      ["type": "http", "url": url, "headers": ["Authorization": "Bearer x"]]
    }
    check("our loopback URL is ours", ClientWiringMerge.isOurs(http(url("mail"))))
    check(
      "on another port too, so a port change is cleaned up",
      ClientWiringMerge.isOurs(http(url("voice-memos", port: 9999))))
    check(
      "Codex's shape is ours",
      ClientWiringMerge.isOurs(["url": url("mail"), "http_headers": ["Authorization": "Bearer x"]]))
    check(
      "a non-/s/ path is not",
      !ClientWiringMerge.isOurs(http("http://127.0.0.1:9999/mcp")))
    check(
      "Bastion's three segments are not",
      !ClientWiringMerge.isOurs(http("http://127.0.0.1:8720/s/prod/stripe")))
    check(
      "localhost is not", !ClientWiringMerge.isOurs(http("http://localhost:8830/s/mail")))
    check("https is not", !ClientWiringMerge.isOurs(http("https://127.0.0.1:8830/s/mail")))
    check(
      "another host is not", !ClientWiringMerge.isOurs(http("http://127.0.0.2:8830/s/mail")))
    check(
      "a surface nobody ships is not",
      !ClientWiringMerge.isOurs(http("http://127.0.0.1:8830/s/stripe")))
    check(
      "a trailing slash or a query is not",
      !ClientWiringMerge.isOurs(http(url("mail") + "/"))
        && !ClientWiringMerge.isOurs(http(url("mail") + "?x=1")))
    check(
      "a port that is not digits is not",
      !ClientWiringMerge.isOurs(http("http://127.0.0.1:/s/mail"))
        && !ClientWiringMerge.isOurs(http("http://127.0.0.1:88a0/s/mail")))

    let bastion = http("http://127.0.0.1:8720/s/prod/stripe")
    let root: [String: Any] = [
      "mcpServers": ["prod-stripe": bastion, "cupertino-mail": http(url("mail"))]
    ]
    let out = ClientWiringMerge.unmerged(from: root, rootKey: "mcpServers")
    let left = out["mcpServers"] as? [String: Any] ?? [:]
    check(
      "Remove Cupertino's entries takes ours and leaves Bastion's",
      left["cupertino-mail"] == nil && deepEqual(left["prod-stripe"], bastion))
  }

  // MARK: - A token file is 0600 from the moment it exists

  /// The temp a write is staged in is the first file a token lands in, before
  /// any chmod could run, so it has to be created 0600. Checked with the umask
  /// cleared, which is what would let a file made any other way come out
  /// world-readable; both the JSON and the TOML path stage through this.
  static func aTokenIsNeverWorldReadable() {
    print("\na token file is 0600 from creation")
    reset()
    let target = scratchHome.appendingPathComponent("mcp.json")
    let previous = umask(0)
    defer { umask(previous) }
    let temp = try? WiringFile.temporaryFile(
      holding: Data("token".utf8), beside: target, secret: true)
    check("the staged temp of a token write is created 0600", temp.flatMap(mode) == 0o600)
    check(
      "and holds the bytes",
      temp.flatMap { try? Data(contentsOf: $0) } == Data("token".utf8))
    if let temp { try? FileManager.default.removeItem(at: temp) }

    _ = try? ClientWiringMerge.write(
      [
        "mcpServers": [
          "cupertino-mail": ClientWiring.httpEntry(
            for: Surface.named("mail")!, token: "t", port: 8830)
        ]
      ],
      to: target, backupSuffix: "cupertino-backup")
    check("a token config written under an open umask is 0600", mode(target) == 0o600)
    let codex = scratchHome.appendingPathComponent("config.toml")
    let text = WiringTOML.spliced(
      WiringTOML.empty, removing: [],
      upserting: [
        "cupertino-mail": ClientWiring.codexHTTPEntry(
          for: Surface.named("mail")!, token: "t", port: 8830)
      ])
    _ = try? WiringFile.write(
      Data(text.utf8), to: codex, backupSuffix: "cupertino-backup", protection: .secret)
    check("and so is a TOML one", mode(codex) == 0o600)

    // `replaceItemAt` keeps the original's permissions, so an existing 0644
    // config would hold the new token at 0644 between the swap and any chmod
    // after it. It has to be 0600 already when the swap happens.
    for (name, holdsToken) in [("cursor.json", true), ("plain.json", false)] {
      let existing = scratchHome.appendingPathComponent(name)
      place("{}", at: existing, mode: 0o644)
      var atSwap: Int?
      WiringFile.beforeSwap = { atSwap = mode($0) }
      defer { WiringFile.beforeSwap = nil }
      // Bytes that differ from the file's: the kit's write skips one that would change
      // nothing, and then there is no swap to look at.
      _ = try? WiringFile.write(
        Data(#"{"a":1}"#.utf8), to: existing, backupSuffix: "cupertino-backup",
        protection: ClientWiringMerge.protection(holdsToken: holdsToken, newFileMode: nil))
      if holdsToken {
        check("an existing 0644 config is already 0600 at the swap", atSwap == 0o600)
        check("and after it", mode(existing) == 0o600)
      } else {
        check(
          "one that holds no token keeps its own mode through the swap",
          atSwap == 0o644 && mode(existing) == 0o644)
      }
    }
  }
}
