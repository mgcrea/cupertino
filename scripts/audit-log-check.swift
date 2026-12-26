import Foundation

/// Asserts that a write the audit log cannot make leaves the chain INTACT.
///
/// The failure this exists for is quiet and reads as its opposite. `AuditLog`
/// seals every record on the main actor and hands the bytes to a queue; the
/// queue used to swallow every error with `try?`. So on a full disk, an
/// immutable file or a permissions change, `seq` and `head` marched on while the
/// file did not, the next record that DID land pointed at a hash the file never
/// received, and `verifyAll` — correctly — reported a broken chain. A full disk
/// read exactly like a forger.
///
/// Now the writer appends only a record that links to what is on disk, the main
/// actor is rewound to match, and the file carries a notice saying how much it
/// is missing. This drives that: three records, then a file made immutable, two
/// more that cannot land, the file released, one more that can — and the chain
/// has to verify from genesis with the loss on the record.
///
/// Run with `make audit-log-check`. The scratch directory comes from the
/// `BridgeProtocol` stub below rather than from the environment, for the reason
/// recorded there.
///
/// A standalone `swiftc` binary rather than an XCTest bundle, for the reason
/// `unit-check.swift` gives: the Xcode project has no test target.

/// Stands in for `BridgeProtocol`, and it is the reason this check can run at
/// all without touching the real log.
///
/// `AuditLog.directory` is built from `AppSupport.directory`, which is built
/// from `BridgeProtocol.socketDirectory`, which is built from
/// `FileManager.homeDirectoryForCurrentUser` — and that ignores `$HOME`
/// entirely. MEASURED: with HOME pointed at a temp directory it still returns
/// the real one. So an earlier version of this file, which set `HOME` and then
/// checked that `HOME` looked like a temp path, was asserting something true
/// about a variable nothing downstream reads, while writing to — and calling
/// `clear()` on — the audit log of whoever ran it. A check that verifies the
/// wrong thing is worse than no check.
///
/// Stubbing the one type that decides the path is the whole fix, and it follows
/// the pattern this file already uses for `KeyStore` and `DemoSeed`. `main`
/// then asserts the REAL directory, not a proxy for it.
enum BridgeProtocol {
  nonisolated(unsafe) static var socketDirectory = NSTemporaryDirectory()
}

/// Stands in for `KeyStore`, as `audit-check.swift` does — `AuditSigning`
/// reaches for it and nothing here signs anything.
enum KeyStore {
  nonisolated(unsafe) static var items: [String: String] = [:]
  static func read(_ account: String) throws -> String? { items[account] }
  static func write(_ account: String, value: String) throws { items[account] = value }
  static func delete(_ account: String) throws { items[account] = nil }
  static func exists(_ account: String) -> Bool { items[account] != nil }
}

/// `AppInfo` reaches for screenshot-mode state, and that pulls half the app in
/// behind it. The log only ever asks it for a version string, in the export.
enum DemoSeed {
  static let isEnabled = false
  static let version = "0.0.0"
}

@main
struct AuditLogCheck {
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

  @MainActor static func record(_ text: String) {
    AuditLog.shared.record(
      LogStore.Entry(at: Date(), surface: "mail", level: .call, text: text, arguments: nil))
  }

  /// Let the hops the writer queued for the main actor run.
  @MainActor static func settle() async {
    AuditLog.shared.flush()
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(50))
    AuditLog.shared.flush()
  }

  @MainActor static func main() async {
    print("\naudit log: a write that fails leaves the chain intact\n")

    // A scratch directory of our own, and the assertion is against the path the
    // log will actually use rather than against an environment variable it does
    // not read.
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("cupertino-audit-log-check-\(getpid())", isDirectory: true)
    BridgeProtocol.socketDirectory = scratch.path
    defer { try? FileManager.default.removeItem(at: scratch) }

    let directory = AuditLog.directory.path
    guard directory.hasPrefix(scratch.path) else {
      print("  FAIL the log would write to \(directory), which is not the scratch directory")
      exit(1)
    }
    check(
      "the log writes inside a scratch directory, not the real one",
      directory.hasPrefix(scratch.path))

    // The registration domain is volatile, so switching the log on here writes
    // no preference anywhere.
    UserDefaults.standard.register(defaults: [AuditLog.enabledKey: true])
    AuditLog.shared.clear()

    for n in 1...3 { record("apple_mail_get_message \(n)") }
    await settle()
    var summary = AuditLog.verifyAll()
    check("three records land and verify", summary.records == 3 && summary.report.isIntact)

    // Make the segment immutable. `chflags uchg` is what a person would do to
    // reproduce this; a full disk and a permissions change fail the same call.
    let segment = AuditLog.segments().last
    check("the segment file exists", segment != nil)
    guard let segment else { exit(1) }
    check(
      "the segment is 0600",
      (try? FileManager.default.attributesOfItem(atPath: segment.path)[.posixPermissions] as? Int)
        == 0o600)
    check("the segment can be locked", chflags(segment.path, UInt32(UF_IMMUTABLE)) == 0)
    AuditLog.shared.releaseSegment()
    let sealedBytes = AuditLog.size(of: segment)

    record("apple_mail_get_message 4")
    record("apple_mail_get_message 5")
    await settle()

    check(
      "nothing reaches a file that cannot be written", AuditLog.size(of: segment) == sealedBytes)
    summary = AuditLog.verifyAll()
    check("the three records on disk still verify", summary.records == 3 && summary.report.isIntact)

    check("the segment can be released", chflags(segment.path, 0) == 0)
    record("apple_mail_get_message 6")
    await settle()

    summary = AuditLog.verifyAll()
    // Three that landed, one that landed after, and the notice the writer files
    // when the disk comes back. The two lost calls, and the notice the FIRST
    // failure tried to file, are exactly what the resumed notice counts.
    check("the chain verifies from genesis after the outage", summary.report.isIntact)
    check("the file holds the survivors and the notice, nothing else", summary.records == 5)

    let text = (try? String(contentsOf: segment, encoding: .utf8)) ?? ""
    let lines = text.split(separator: "\n").map(String.init)
    check(
      "the notice names how many records were lost",
      lines.last?.contains("3 record(s) were not written") == true)
    check(
      "the notice comes from the log itself", lines.last?.contains("\"surface\":\"audit\"") == true)
    check(
      "the lost calls are not in the file",
      !text.contains("get_message 4") && !text.contains("get_message 5"))
    check("the call after the outage is", text.contains("get_message 6"))

    // Sequence numbers are contiguous — the rewind reused the numbers of the
    // records that never landed, rather than leaving a hole that reads as a
    // truncation.
    let seqs = lines.compactMap { line -> Int? in
      guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
      else { return nil }
      return object["seq"] as? Int
    }
    check("sequence numbers are contiguous", seqs == Array(1...5))

    // And the log keeps working: a second streak gets its own notice.
    check("the segment can be locked again", chflags(segment.path, UInt32(UF_IMMUTABLE)) == 0)
    AuditLog.shared.releaseSegment()
    record("apple_mail_get_message 7")
    await settle()
    check("the segment can be released again", chflags(segment.path, 0) == 0)
    record("apple_mail_get_message 8")
    await settle()
    summary = AuditLog.verifyAll()
    check(
      "a second outage is accounted for the same way",
      summary.report.isIntact && summary.records == 7)

    // A relaunch over an empty last segment: the sink creates the file before
    // writing, so a write that fails then (a full disk) and a quit during that
    // streak leave one behind. The chain on disk is undamaged, so it has to
    // carry on from the last record that landed rather than from genesis.
    AuditLog.shared.releaseSegment()
    let empty = AuditLog.url(for: AuditLog.number(of: segment) + 1)
    check(
      "an empty segment can be left behind",
      FileManager.default.createFile(
        atPath: empty.path, contents: nil, attributes: [.posixPermissions: 0o600]))
    let relaunched = AuditLog()
    relaunched.record(
      LogStore.Entry(
        at: Date(), surface: "mail", level: .call, text: "apple_mail_get_message 9",
        arguments: nil))
    relaunched.flush()
    summary = AuditLog.verifyAll()
    check(
      "a relaunch over an empty segment carries the chain on rather than restarting it",
      summary.report.isIntact && summary.records == 8)

    // Verifying off the main thread. The Activity pane verified on every open,
    // on the main thread: about 13 s of CPU at the default 100 MB names-only
    // cap. It now verifies on the writer's own serial queue, which is what
    // keeps a verifier from reading a half-written last line — so a
    // verification asked for right after five records are QUEUED, with no
    // flush, has to see all five and an intact chain. (The race itself does
    // not reproduce here: the writer keeps up with the sealing, so even a
    // main-thread verify sees every record. This pins the contract.)
    for n in 10..<15 {
      relaunched.record(
        LogStore.Entry(
          at: Date(), surface: "mail", level: .call, text: "apple_mail_get_message \(n)",
          arguments: nil))
    }
    summary = await relaunched.verifyInBackground()
    check(
      "a background verification sees every record queued before it, and the chain intact",
      summary.report.isIntact && summary.records == 13)

    // A crash part way through a character: the last line is not a record, and
    // the bytes are not UTF-8. Read as a string, that made the whole segment
    // unreadable, so it vanished from Verify and Export without a word and the
    // next record started a second chain from genesis.
    if let torn = AuditLog.segments().last, let handle = try? FileHandle(forWritingTo: torn) {
      relaunched.releaseSegment()
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data(#"{"v":1,"seq":14,"text":"caf"#.utf8) + [0xC3])
      try? handle.close()
      let after = AuditLog()
      after.record(
        LogStore.Entry(
          at: Date(), surface: "mail", level: .call, text: "apple_mail_get_message 16",
          arguments: nil))
      after.flush()
      summary = AuditLog.verifyAll()
      check("a segment cut inside a character is still read", summary.records == 14)
      check(
        "only the cut line is reported, and the chain carries on past it",
        summary.report.failures.count == 1
          && summary.report.failures.first.map { "\($0)".hasPrefix("unreadable") } == true)
      check(
        "the record after it goes in a new file, not onto the cut line",
        AuditLog.segments().last.map(AuditLog.number(of:)) == AuditLog.number(of: torn) + 1)

      // The same crash on the first write into a new file: nothing whole in it
      // to carry on from, so the file before it says where the chain was.
      after.releaseSegment()
      let alone = AuditLog.directory.appendingPathComponent(
        String(format: "audit-%04d.jsonl", AuditLog.number(of: torn) + 2))
      try? Data(#"{"v":1,"seq":"#.utf8).write(to: alone)
      let again = AuditLog()
      again.record(
        LogStore.Entry(
          at: Date(), surface: "mail", level: .call, text: "apple_mail_get_message 17",
          arguments: nil))
      again.flush()
      summary = AuditLog.verifyAll()
      check(
        "a file holding only a cut line does not restart the chain",
        summary.records == 15 && summary.report.failures.count == 2
          && summary.report.failures.allSatisfy { "\($0)".hasPrefix("unreadable") })

      let folder = scratch.appendingPathComponent("export", isDirectory: true)
      let exported = try? after.export(to: folder, sign: false)
      let manifest =
        (try? String(contentsOf: folder.appendingPathComponent("manifest.json"), encoding: .utf8))
        ?? ""
      let digest = (try? Data(contentsOf: torn)).map { AuditChain.digest($0) } ?? "none"
      check(
        "an export carries the damaged file, by the digest of its own bytes",
        exported?.segments == AuditLog.segments().count && manifest.contains(digest)
          && manifest.contains("\"intact\":false"))
    } else {
      check("a segment could be cut short", false)
    }

    contentReachesDisk()

    print("\n\(checks - failures)/\(checks) passed\n")
    if failures > 0 { exit(1) }
  }

  /// The one question the Activity pane's last switch has to answer: does the
  /// text of a mail actually land in the file?
  ///
  /// The pane used to gate "…including message contents" on the APP-WIDE
  /// content switch, while what wins at runtime is the surface's own override.
  /// So it could sit greyed out while contents went to disk, and could not be
  /// turned on when a surface's override was the only one set. Pure, so every
  /// switch is pinned here without a preference written.
  static func contentReachesDisk() {
    print("\naudit log: when a surface's contents reach the file\n")
    func reaches(
      enabled: Bool = true, payloads: Bool = true, content: Bool = true,
      surface: Bool = true, mode: CallCapture.Mode = .arguments
    ) -> Bool {
      AuditLog.contentReachesDisk(
        auditEnabled: enabled, payloads: payloads, content: content,
        surfaceCapturesContent: surface, surfaceMode: mode)
    }
    check("all five switches on: it does", reaches())
    check("with results recorded too", reaches(mode: .argumentsAndResults))
    check("not with the file off", !reaches(enabled: false))
    check("not without payloads in the file", !reaches(payloads: false))
    check("not without the file's own content switch", !reaches(content: false))
    check("not when the surface records no contents", !reaches(surface: false))
    check("not when the surface records names only", !reaches(mode: .off))
  }
}
