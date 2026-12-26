import SwiftUI

/// What changed, in the build you are running.
///
/// Generated from the repository's `CHANGELOG.md` by `make changelog`, the same
/// way `SurfaceCatalog` is generated from `surfaces.json` and for the same
/// reason: a copy nobody regenerates is a copy that rots, and here it would rot
/// into the worst possible shape — release notes that confidently describe a
/// different build.
///
/// **Why generated rather than bundled.** The obvious alternative is to ship
/// `CHANGELOG.md` as a resource and parse it at launch. Baking the text in at
/// generation time means the parse happens once, in Node, where
/// `make changelog-check` can assert the result, rather than on every launch
/// where nothing can — and it keeps a markdown parser out of an app that
/// deliberately carries no dependency it does not need.
///
/// Every string below is **raw markdown**. The generator does not decide what
/// bold looks like; `markdown(_:_:)` renders it.
///
/// The list is capped — see `SHOWN` in `scripts/generate-changelog.mjs` —
/// because this is the pane you open after updating, not an archive. The full
/// history is a link away, and `CHANGELOG.md` remains the source of truth.
nonisolated enum Changelog {
  /// One released version.
  struct Release: Identifiable, Hashable {
    /// `"1.17.0"`. Compared against the marketing version and the seen key.
    let version: String
    /// `"2026-09-07"`. Kept as the ISO string the CHANGELOG wrote rather than a
    /// `Date` literal: a `Date(timeIntervalSince1970:)` in a generated file is
    /// unreadable in a diff, and formatting at generation time would bake the
    /// generating machine's locale into every build.
    let date: String
    let sections: [Section]

    var id: String { version }
  }

  /// One `### Added` / `### Fixed` block.
  ///
  /// `name` is whatever the CHANGELOG wrote. This file does not stick to the
  /// Keep a Changelog set — there is a `### Removed` and a `### Security` in
  /// recent releases — so nothing here is an enum.
  struct Section: Identifiable, Hashable {
    let name: String
    /// The prose that can sit between the heading and the first bullet.
    /// Dropping it silently shortens the notes, which is exactly the kind of
    /// loss nothing would report.
    let lead: [String]
    let entries: [Entry]

    var id: String { name }
  }

  /// One bullet.
  struct Entry: Identifiable, Hashable {
    /// Emitted rather than derived, so `ForEach` has a stable identity without
    /// hashing prose or inventing a `UUID` that changes every render.
    ///
    /// Unique across the whole **release**, not within its section. SwiftUI
    /// flattens the section/entry `ForEach` pair inside a `Form`, so
    /// per-section numbering collides as soon as a release has two sections —
    /// and the pane then draws the first section's bullet a second time in
    /// place of the second section's. It looks like a duplicated entry, not
    /// like an identity bug, which is why it is worth a paragraph.
    let ordinal: Int
    /// The leading `**…**`, asterisks removed — or nil. Not every bullet in
    /// this file opens with one, so this is an optional by observation rather
    /// than by caution.
    let headline: String?
    /// The rest, one string per paragraph.
    let body: [String]

    var id: Int { ordinal }
  }

  /// Where the full history lives, since only the most recent releases are here.
  static let historyURL = URL(
    string: "https://github.com/mgcrea/cupertino/blob/main/CHANGELOG.md")!

  // MARK: - Which build this is

  /// The marketing version alone: no build number, no `-dev`, no demo override.
  ///
  /// Neither `AppInfo.version` nor `AppInfo.shortVersion` will do. The first is
  /// `"1.17.0 (119)"` and the second appends `developmentSuffix` and returns
  /// `DemoSeed.version` under a capture — both correct for showing a human, and
  /// both wrong for comparing against a version string written in a defaults
  /// key, where `"1.17.0-dev"` would never equal anything.
  static var marketingVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
  }

  /// Whether this build was compiled with `[Unreleased]` still meaning
  /// something. See `unreleased`.
  static var showsUnreleased: Bool {
    #if DEBUG
      return true
    #else
      return false
    #endif
  }

  /// `a` is a later release than `b`, comparing dotted numbers.
  ///
  /// Written here rather than reached for elsewhere because the app has no
  /// version comparator: `AppInfo.major` takes the first component and stops.
  /// Numeric per component, so `1.10.0` is correctly newer than `1.9.0` — the
  /// comparison a lexicographic one gets backwards, and the one this app is
  /// about to need every release.
  ///
  /// Anything non-numeric compares as 0, which makes an unparseable version
  /// "not newer" rather than a crash. Nothing here is worth a trap.
  static func isVersion(_ a: String, newerThan b: String) -> Bool {
    let left = a.split(separator: ".").map { Int($0) ?? 0 }
    let right = b.split(separator: ".").map { Int($0) ?? 0 }
    for index in 0..<max(left.count, right.count) {
      let l = index < left.count ? left[index] : 0
      let r = index < right.count ? right[index] : 0
      if l != r { return l > r }
    }
    return false
  }

  // MARK: - Seen

  /// The last version whose notes were actually read.
  ///
  /// A marketing version string, not a bool: the question the indicator answers
  /// is "did anything ship since you last looked", which needs the comparison.
  static let seenKey = "changelogSeenVersion"

  /// Seed the seen version on a launch that has never set it.
  ///
  /// Without this, a fresh install lights every indicator in the app on first
  /// launch — the key is absent, so everything looks unread, and Cupertino
  /// greets somebody who has never run it with "five new releases". An upgrade
  /// from a build that predates this pane is indistinguishable from that fresh
  /// install (neither wrote the key), so both are treated as caught up. The cost
  /// is that the indicator does nothing until the *next* release; the
  /// alternative costs every new user a false badge.
  static func markSeenIfUnset() {
    guard UserDefaults.standard.string(forKey: seenKey) == nil else { return }
    markSeen()
  }

  /// Record that the notes for this build have been read.
  static func markSeen() {
    UserDefaults.standard.set(marketingVersion, forKey: seenKey)
  }

  /// Releases newer than the last one whose notes were read.
  ///
  /// Empty rather than everything when the key is unset — see
  /// `markSeenIfUnset()`.
  static var unseen: [Release] {
    guard let seen = UserDefaults.standard.string(forKey: seenKey), !seen.isEmpty else { return [] }
    return releases.filter { isVersion($0.version, newerThan: seen) }
  }

  /// Whether to draw an indicator anywhere.
  ///
  /// False under a screenshot capture, unconditionally. The indicator depends on
  /// a defaults value the capture run does not set, so without this guard a dot
  /// appears in the sidebar footer of the golden plates depending on what the
  /// developer's machine happened to have read — drift with no code change
  /// behind it, which is the hardest kind to explain.
  static var hasUnseen: Bool {
    if DemoSeed.isEnabled { return false }
    return !unseen.isEmpty
  }

  // MARK: - Rendering

  /// One markdown string as `Text` can draw it.
  ///
  /// `Text` honours `**bold**`, `_italic_` and links from an `AttributedString`
  /// on its own. It does nothing at all for `` `code` `` — the markdown parser
  /// records that as a semantic `inlinePresentationIntent` and applies no font —
  /// so the loop below is the whole of the missing half. This CHANGELOG is dense
  /// with tool and symbol names, so that is most of what it renders.
  ///
  /// The style is a parameter because setting `.font` on a run **overrides** the
  /// view's own `.font()` for that run: a body-sized helper used inside a
  /// caption makes one word jump a size. And the emphasis has to be reapplied,
  /// because headlines here contain code spans inside the bold — assigning a
  /// plain monospaced font would silently un-bold them.
  ///
  /// Note that `Text("**bold**")` renders markdown only for string *literals*,
  /// through the `LocalizedStringKey` overload. Every string here is a variable,
  /// which takes the `StringProtocol` overload and draws the asterisks. So this
  /// is not an embellishment; without it the pane shows raw markdown.
  static func markdown(_ source: String, _ style: Font.TextStyle = .body) -> AttributedString {
    guard
      var text = try? AttributedString(
        markdown: source,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    else {
      // Literal asterisks are ugly and honest. Nothing here is worth a crash.
      return AttributedString(source)
    }
    for run in text.runs {
      guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
      var font = Font.system(style, design: .monospaced)
      if intent.contains(.stronglyEmphasized) { font = font.bold() }
      if intent.contains(.emphasized) { font = font.italic() }
      text[run.range].font = font
    }
    return text
  }

  // MARK: - Generated

  // <generated:changelog> generated from CHANGELOG.md by `make changelog` — do not edit by hand

  /// The most recent 5 releases, newest first.
  ///
  /// Split into one `let` per release rather than a single nested literal.
  /// Swift's expression type-checker is superlinear in the depth of an array
  /// literal, and this one is releases of sections of entries of strings — the
  /// exact shape that turns into a multi-second type-check with no diagnostic.
  // swift-format-ignore
  static let releases: [Release] = [v1_48_0, v1_47_0, v1_46_1, v1_46_0, v1_45_1]

  // swift-format-ignore
  private static let v1_48_0: Release = Release(
    version: "1.48.0",
    date: "2026-12-22",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "A closed app is opened when a tool needs it.",
            body: [
              "Mail, Notes and Reminders tools that cannot answer without their app used to refuse and ask for it to be opened. Cupertino now opens it behind the app you are using, waits for it, and answers. The Simulator tools open Simulator.app or DeviceHub the same way; they do not choose a device to boot. Anything answered from disk still opens nothing, and neither do diagnostics or background refreshes. Turn it off in Settings › General › Closed apps, or with `APPLE_MAIL_OPEN_APP=0` and its Notes and Reminders equivalents.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Safari picks from a page's custom lists.",
            body: [
              "Many forms draw their own dropdown instead of using the browser's. Once such a list is open, `apple_safari_page_elements` lists its choices as `kind: \"option\"`, and `apple_safari_click` picks one.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 2,
            headline: "Safari sees radio buttons and checkboxes a page restyles.",
            body: [
              "Some forms hide the real control and draw their own beside it, so it was missing from the list. It is now listed through its visible label, with whether it is ticked, and can be clicked. A hidden or disabled choice is refused.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_47_0: Release = Release(
    version: "1.47.0",
    date: "2026-12-15",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Help › Check for Updates….",
            body: [
              "The Help menu checks for a new Cupertino at once, as Settings › Updates › Check Now does. It is listed while a window is open. Starting a check there asks even when automatic checks are off, and leaves them off.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 1,
            headline: "Mail reads one page of a message.",
            body: [
              "Getting a message's source used to open the whole file, attachments included, to return one page. It now reads the length and the page you asked for. A page ends on a character boundary, so the pages join back into the message.",
            ]),
          Entry(
            ordinal: 2,
            headline: "A Mail body search no longer holds the server.",
            body: [
              "Scanning message bodies gives way between messages, so other requests are not stuck behind it, and stops when the call is cancelled instead of running the scan to the end.",
            ]),
          Entry(
            ordinal: 3,
            headline: "Safari notices a page's answer sooner.",
            body: [
              "The first looks wait 20 ms, then 40, then 80, and 150 ms from then on. A fast click no longer waits out a flat 150 ms.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 4,
            headline: "A message in an account you excluded is refused.",
            body: [
              "With `APPLE_MAIL_ACCOUNTS` set, lists left those accounts out, but opening a message by its ref still asked Mail, because the ref carries the account's id. That ref is refused before Mail is asked anything.",
            ]),
          Entry(
            ordinal: 5,
            headline: "A long body Mail itself returns is cut on a character.",
            body: [
              "The fallback that asks Mail truncated a long body in the middle of a character. It now cuts on a character boundary and marks the cut the same way a body read from the file does.",
            ]),
          Entry(
            ordinal: 6,
            headline: "A Safari command runs once.",
            body: [
              "Two polls arriving together could both be handed the same command and both act on it. The command is renamed aside, and only the poll whose rename succeeds runs it.",
            ]),
          Entry(
            ordinal: 7,
            headline: "A Safari page is stored once it has loaded.",
            body: [
              "A capture was counted as saved the moment it was sent, so a page that had not finished rendering could stay stored as its empty shell and the retry never went out. It is counted only when the store confirms it.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_46_1: Release = Release(
    version: "1.46.1",
    date: "2026-12-14",
    sections: [
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Desktop reads a window in fewer trips.",
            body: [
              "Role, identifier, title, description and children are read together, so a walk of Finder that took two to four seconds now takes about one. Other apps vary with how they answer.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 1,
            headline: "A cancelled run stops where it is.",
            body: [
              "Esc during a scripted run is noticed between steps, during a wait, and after a step has found its element but before it presses or types. The rest of a wait is not sat out.",
            ]),
          Entry(
            ordinal: 2,
            headline: "One match on a cut-short walk is not acted on.",
            body: [
              "A step that finds a single element on a walk stopped by its time or node limit used to act on it. Others the walk never reached may match too, so the step refuses, and says to narrow the match or to pass `index: 0` for the one it saw.",
            ]),
          Entry(
            ordinal: 3,
            headline: "An app outside Desktop's reach is refused before Accessibility is asked for.",
            body: [
              "Asking about an application Cupertino does not broker, while \"Reach any application\" is off, used to send you to System Settings for a grant that would not help. It is refused as out of reach first.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_46_0: Release = Release(
    version: "1.46.0",
    date: "2026-12-10",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Safari attaches files to a page's upload fields.",
            body: [
              "A drop zone (\"drag your document here\") hides its file input, so agents could not see it and asked you to drag the documents in by hand. `apple_safari_page_elements` now lists it as `kind: \"file\"`, with the types it accepts, and `apple_safari_fill` takes `files`, the paths of the documents, and attaches them as the file picker would. A file of a type the field does not take, or a second file in a one-file field, is refused before anything is attached. Up to 10 MB at a time, and never a file from `~/Library` other than iCloud Drive, where Mail, Messages and other apps keep their data.",
            ]),
          Entry(
            ordinal: 1,
            headline: "Safari presses keys in a page.",
            body: [
              "`apple_safari_key` presses Tab or Shift-Tab to move between fields, so a form that checks a field when you leave it gets the chance, and Escape, Enter, the arrows, Home, End and Page Up/Down for menus, dialogs and autocompletes. The answer names what has focus afterwards. Enter does not submit a form; `apple_safari_submit` does.",
            ]),
        ]),
    ])

  // swift-format-ignore
  private static let v1_45_1: Release = Release(
    version: "1.45.1",
    date: "2026-11-28",
    sections: [
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "Configure no longer resets what you set on Cupertino's entries.",
            body: [
              "Pressing Configure or Update rewrote each Cupertino entry whole, so a server you had switched off in your client (`disabled: true`, which `agy mcp disable` writes, or Codex's `enabled = false`) came back on, and a timeout or tool list you had added went. Only the keys Cupertino writes are replaced now; switching between HTTP and the bridge still leaves nothing of the old shape. In Codex's `config.toml`, a setting Cupertino could not write back as it was, such as a decimal timeout, is refused by line rather than dropped.",
            ]),
        ]),
    ])

  /// Work that is written down but not shipped.
  ///
  /// `nil` in any tagged build: CI asserts the CHANGELOG's head section is the
  /// tag's version, so there is no `[Unreleased]` left to emit by then. The
  /// pane shows it in debug builds only, where it is true of what is running.
  // swift-format-ignore
  private static let unreleasedRelease: Release = Release(
    version: "Unreleased",
    date: "",
    sections: [
      Section(
        name: "Added",
        lead: [],
        entries: [
          Entry(
            ordinal: 0,
            headline: "The on-screen notice can sit further from the edge.",
            body: [
              "Settings › General › On-screen notice has a \"Distance from the edge\" slider, from 0 to 200 points. A sample card follows it as you drag. It starts at 20, where the card has always been, and the Shell card uses the same distance.",
            ]),
        ]),
      Section(
        name: "Changed",
        lead: [],
        entries: [
          Entry(
            ordinal: 1,
            headline: "Removing a cookie site takes effect at once.",
            body: [
              "Taking a site out of Safari's Sites field reached only sessions started later, so a running one could still read its cookies. Sessions that had the site now stop. The field is saved when you press Return or leave it, not at every keystroke.",
            ]),
          Entry(
            ordinal: 2,
            headline: "Safari refuses to click a disabled button.",
            body: [
              "The browser ignores such a click, but the tool answered that it had clicked. A button that is only marked disabled for assistive tools is still clicked, and the answer says so.",
            ]),
        ]),
      Section(
        name: "Fixed",
        lead: [],
        entries: [
          Entry(
            ordinal: 3,
            headline: "Two Mail attachments with the same name stay apart.",
            body: [
              "Rewriting a closed draft that held two files called `image.png` could attach the first one twice, then delete the original draft and lose the second. When the two cannot be told apart, the draft is left alone.",
            ]),
          Entry(
            ordinal: 4,
            headline: "Open drafts from an account you excluded stay private.",
            body: [
              "With `APPLE_MAIL_ACCOUNTS` set, `apple_mail_list_open_drafts` still showed every compose window. It now shows those from the accounts you allow and only counts the rest, and `apple_mail_update_draft` does not edit them.",
            ]),
          Entry(
            ordinal: 5,
            headline: "Mail reads accents and symbols in HTML messages.",
            body: [
              "Many came back as code, such as `&eacute;`, so a body search missed the words. One malformed code could also fail the whole read.",
            ]),
          Entry(
            ordinal: 6,
            headline: "A Mail message keeps its first paragraph.",
            body: [
              "Some messages have parts with no headers of their own, and their opening was taken for headers and dropped.",
            ]),
          Entry(
            ordinal: 7,
            headline: "A long Mail conversation shows its latest messages.",
            body: [
              "`apple_mail_get_thread` kept the oldest ones and did not say that any were missing. It now keeps the newest, and gives the total.",
            ]),
          Entry(
            ordinal: 8,
            headline: "Safari cannot upload from your Library folder by another path.",
            body: [
              "Files in `~/Library` were refused by the spelling of their path, and another spelling of the same folder got past.",
            ]),
          Entry(
            ordinal: 9,
            headline: "Safari's `wait_for` follows a page change.",
            body: [
              "Waiting for a confirmation right after a click could keep asking the page being left, and run out of time with the confirmation on screen.",
            ]),
          Entry(
            ordinal: 10,
            headline: "Safari attaches files to more upload fields.",
            body: [
              "Fields that accept `*/*`, `*` or `image/jpg` refused every file.",
            ]),
          Entry(
            ordinal: 11,
            headline: "Safari says when a field will not take a value.",
            body: [
              "A date, time, number, colour or slider field given something it cannot use went empty or took a value of its own, and the tool reported success. It now refuses, says what the field takes, and puts back what was there.",
            ]),
          Entry(
            ordinal: 12,
            headline: "Maps sees your first favorite and first Guide without a restart.",
            body: [
              "Saved after Cupertino had started, they were not listed.",
            ]),
          Entry(
            ordinal: 13,
            headline: "Maps adds the favorite you asked for.",
            body: [
              "A place that was only your Home or Work was taken for an existing favorite and not added, and one saved under your own label could be added twice.",
            ]),
          Entry(
            ordinal: 14,
            headline: "Voice Memos finds a phrase said across a pause.",
            body: [
              "The search looked at one stretch of speech at a time, so a phrase with a pause in it was reported as not said.",
            ]),
          Entry(
            ordinal: 15,
            headline: "Your default microphone comes back after a recording.",
            body: [
              "Recording from another one makes it the Mac's default input, and it stayed that way for every app. A default you change during the recording is kept.",
            ]),
          Entry(
            ordinal: 16,
            headline: "An impossible Desktop coordinate no longer quits Cupertino.",
            body: [
              "A click, hover, drag or scroll at a huge coordinate crashed the app and every session in it. It is refused.",
            ]),
          Entry(
            ordinal: 17,
            headline: "A long Desktop step is not cut off.",
            body: [
              "A wait or a long piece of typing past 45 seconds had its session ended while it ran, and the answer blamed you for pressing Stop.",
            ]),
          Entry(
            ordinal: 18,
            headline: "Desktop lists an element with a very long text.",
            body: [
              "A text too long for one answer hid itself and everything after it. It is now cut, with its full length given.",
            ]),
          Entry(
            ordinal: 19,
            headline: "A busy Mac no longer blocks opening an app for a minute.",
            body: [
              "When Cupertino could not tell whether Mail, Notes or Reminders was open, it counted that as a failed opening and refused to try again.",
            ]),
          Entry(
            ordinal: 20,
            headline: "Very large calls appear in Activity.",
            body: [
              "A tool call over 1 MB ran without being recorded in Activity or the audit log. It is now recorded by name and size, without its arguments.",
            ]),
          Entry(
            ordinal: 21,
            headline: "The audit log survives a write cut short.",
            body: [
              "A crash in the middle of a character hid the whole file from Verify and Export, and the log started over. The damaged line is now reported, and the log carries on.",
            ]),
          Entry(
            ordinal: 22,
            headline: "Claude Code's token is revoked with its last folder.",
            body: [
              "Removing the last folder that used it left the token valid.",
            ]),
          Entry(
            ordinal: 23,
            headline: "HTTP clients are told when a call will not be answered.",
            body: [
              "Quitting, moving the port or a session ending left them waiting until they timed out. They now get an error, and a call the client cancelled is closed.",
            ]),
          Entry(
            ordinal: 24,
            headline: "A second copy of Cupertino cannot take over HTTP clients.",
            body: [
              "Changing the port in a copy that was not serving started a second endpoint and moved your clients to it.",
            ]),
        ]),
    ])

  // swift-format-ignore
  static let unreleased: Release? = unreleasedRelease
  // </generated:changelog>
}
