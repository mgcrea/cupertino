# Changelog

Notable changes to this repository. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and every published artifact follows
[semantic versioning](https://semver.org/spec/v2.0.0.html).

<!-- <generated:version> generated from package.json by `make version` — do not edit by hand -->

Releases are tagged per artifact, and a tag names what it publishes: `mail-v1.48.0`,
`notes-v1.48.0`, `reminders-v1.48.0`, `core-v1.48.0` for the npm packages, and `app-v1.48.0` for the
signed macOS app. GitHub release notes are generated from commits; this file is the curated
summary.
<!-- </generated:version> -->

## [Unreleased]

### Added

- **The on-screen notice can sit further from the edge.** Settings › General › On-screen notice has
  a "Distance from the edge" slider, from 0 to 200 points. A sample card follows it as you drag. It
  starts at 20, where the card has always been, and the Shell card uses the same distance.

### Changed

- **Removing a cookie site takes effect at once.** Taking a site out of Safari's Sites field reached
  only sessions started later, so a running one could still read its cookies. Sessions that had the
  site now stop. The field is saved when you press Return or leave it, not at every keystroke.
- **Safari refuses to click a disabled button.** The browser ignores such a click, but the tool
  answered that it had clicked. A button that is only marked disabled for assistive tools is still
  clicked, and the answer says so.

### Fixed

- **Two Mail attachments with the same name stay apart.** Rewriting a closed draft that held two
  files called `image.png` could attach the first one twice, then delete the original draft and lose
  the second. When the two cannot be told apart, the draft is left alone.
- **Open drafts from an account you excluded stay private.** With `APPLE_MAIL_ACCOUNTS` set,
  `apple_mail_list_open_drafts` still showed every compose window. It now shows those from the
  accounts you allow and only counts the rest, and `apple_mail_update_draft` does not edit them.
- **Mail reads accents and symbols in HTML messages.** Many came back as code, such as `&eacute;`,
  so a body search missed the words. One malformed code could also fail the whole read.
- **A Mail message keeps its first paragraph.** Some messages have parts with no headers of their
  own, and their opening was taken for headers and dropped.
- **A long Mail conversation shows its latest messages.** `apple_mail_get_thread` kept the oldest
  ones and did not say that any were missing. It now keeps the newest, and gives the total.
- **Safari cannot upload from your Library folder by another path.** Files in `~/Library` were
  refused by the spelling of their path, and another spelling of the same folder got past.
- **Safari's `wait_for` follows a page change.** Waiting for a confirmation right after a click could
  keep asking the page being left, and run out of time with the confirmation on screen.
- **Safari attaches files to more upload fields.** Fields that accept `*/*`, `*` or `image/jpg`
  refused every file.
- **Safari says when a field will not take a value.** A date, time, number, colour or slider field
  given something it cannot use went empty or took a value of its own, and the tool reported
  success. It now refuses, says what the field takes, and puts back what was there.
- **Maps sees your first favorite and first Guide without a restart.** Saved after Cupertino had
  started, they were not listed.
- **Maps adds the favorite you asked for.** A place that was only your Home or Work was taken for an
  existing favorite and not added, and one saved under your own label could be added twice.
- **Voice Memos finds a phrase said across a pause.** The search looked at one stretch of speech at
  a time, so a phrase with a pause in it was reported as not said.
- **Your default microphone comes back after a recording.** Recording from another one makes it the
  Mac's default input, and it stayed that way for every app. A default you change during the
  recording is kept.
- **An impossible Desktop coordinate no longer quits Cupertino.** A click, hover, drag or scroll at a
  huge coordinate crashed the app and every session in it. It is refused.
- **A long Desktop step is not cut off.** A wait or a long piece of typing past 45 seconds had its
  session ended while it ran, and the answer blamed you for pressing Stop.
- **Desktop lists an element with a very long text.** A text too long for one answer hid itself and
  everything after it. It is now cut, with its full length given.
- **A busy Mac no longer blocks opening an app for a minute.** When Cupertino could not tell whether
  Mail, Notes or Reminders was open, it counted that as a failed opening and refused to try again.
- **Very large calls appear in Activity.** A tool call over 1 MB ran without being recorded in
  Activity or the audit log. It is now recorded by name and size, without its arguments.
- **The audit log survives a write cut short.** A crash in the middle of a character hid the whole
  file from Verify and Export, and the log started over. The damaged line is now reported, and the
  log carries on.
- **Claude Code's token is revoked with its last folder.** Removing the last folder that used it left
  the token valid.
- **HTTP clients are told when a call will not be answered.** Quitting, moving the port or a session
  ending left them waiting until they timed out. They now get an error, and a call the client
  cancelled is closed.
- **A second copy of Cupertino cannot take over HTTP clients.** Changing the port in a copy that was
  not serving started a second endpoint and moved your clients to it.

## [1.48.0] - 2026-12-22

**Tools open the app they need.** If Mail, Notes, Reminders or the Simulator is closed, it opens
behind the app you are using instead of asking you to. Safari picks from custom lists.

### Added

- **A closed app is opened when a tool needs it.** Mail, Notes and Reminders tools that cannot
  answer without their app used to refuse and ask for it to be opened. Cupertino now opens it behind
  the app you are using, waits for it, and answers. The Simulator tools open Simulator.app or
  DeviceHub the same way; they do not choose a device to boot. Anything answered from disk still
  opens nothing, and neither do diagnostics or background refreshes. Turn it off in Settings ›
  General › Closed apps, or with `APPLE_MAIL_OPEN_APP=0` and its Notes and Reminders equivalents.
- **Safari picks from a page's custom lists.** Many forms draw their own dropdown instead of using
  the browser's. Once such a list is open, `apple_safari_page_elements` lists its choices as
  `kind: "option"`, and `apple_safari_click` picks one.

### Fixed

- **Safari sees radio buttons and checkboxes a page restyles.** Some forms hide the real control and
  draw their own beside it, so it was missing from the list. It is now listed through its visible
  label, with whether it is ticked, and can be clicked. A hidden or disabled choice is refused.

## [1.47.0] - 2026-12-15

**Mail and Safari answer faster.** Help can check for an update. Reading a Mail message takes the
page you asked for instead of the whole file, and a message in an account you excluded is refused.
A Safari page command goes to one tab.

### Added

- **Help › Check for Updates….** The Help menu checks for a new Cupertino at once, as Settings ›
  Updates › Check Now does. It is listed while a window is open. Starting a check there asks even
  when automatic checks are off, and leaves them off.

### Changed

- **Mail reads one page of a message.** Getting a message's source used to open the whole file,
  attachments included, to return one page. It now reads the length and the page you asked for. A
  page ends on a character boundary, so the pages join back into the message.
- **A Mail body search no longer holds the server.** Scanning message bodies gives way between
  messages, so other requests are not stuck behind it, and stops when the call is cancelled
  instead of running the scan to the end.
- **Safari notices a page's answer sooner.** The first looks wait 20 ms, then 40, then 80, and
  150 ms from then on. A fast click no longer waits out a flat 150 ms.

### Fixed

- **A message in an account you excluded is refused.** With `APPLE_MAIL_ACCOUNTS` set, lists left
  those accounts out, but opening a message by its ref still asked Mail, because the ref carries
  the account's id. That ref is refused before Mail is asked anything.
- **A long body Mail itself returns is cut on a character.** The fallback that asks Mail truncated
  a long body in the middle of a character. It now cuts on a character boundary and marks the cut
  the same way a body read from the file does.
- **A Safari command runs once.** Two polls arriving together could both be handed the same
  command and both act on it. The command is renamed aside, and only the poll whose rename
  succeeds runs it.
- **A Safari page is stored once it has loaded.** A capture was counted as saved the moment it was
  sent, so a page that had not finished rendering could stay stored as its empty shell and the
  retry never went out. It is counted only when the store confirms it.

### Internal

- Mail opens the envelope index once per request and resolves mailboxes once.
- A Safari capture is cut to what is stored (256 KB of text, 1 MB of HTML) in the page, before it
  crosses to the extension.

## [1.46.1] - 2026-12-14

**Desktop reads windows faster.** A walk of Finder that took a few seconds now takes about one,
and a run you cancel stops between steps instead of finishing the one it was on.

### Changed

- **Desktop reads a window in fewer trips.** Role, identifier, title, description and children are
  read together, so a walk of Finder that took two to four seconds now takes about one. Other apps
  vary with how they answer.

### Fixed

- **A cancelled run stops where it is.** Esc during a scripted run is noticed between steps, during
  a wait, and after a step has found its element but before it presses or types. The rest of a wait
  is not sat out.
- **One match on a cut-short walk is not acted on.** A step that finds a single element on a walk
  stopped by its time or node limit used to act on it. Others the walk never reached may match too,
  so the step refuses, and says to narrow the match or to pass `index: 0` for the one it saw.
- **An app outside Desktop's reach is refused before Accessibility is asked for.** Asking about
  an application Cupertino does not broker, while "Reach any application" is off, used to send you
  to System Settings for a grant that would not help. It is refused as out of reach first.

## [1.46.0] - 2026-12-10

**Safari attaches documents and presses keys.** Agents can put files from your Mac into a page’s upload fields and drop zones, and press Tab, Escape, Enter and the arrows in a page.

### Added

- **Safari attaches files to a page's upload fields.** A drop zone ("drag your document here")
  hides its file input, so agents could not see it and asked you to drag the documents in by hand.
  `apple_safari_page_elements` now lists it as `kind: "file"`, with the types it accepts, and
  `apple_safari_fill` takes `files`, the paths of the documents, and attaches them as the file
  picker would. A file of a type the field does not take, or a second file in a one-file field, is
  refused before anything is attached. Up to 10 MB at a time, and never a file from `~/Library`
  other than iCloud Drive, where Mail, Messages and other apps keep their data.
- **Safari presses keys in a page.** `apple_safari_key` presses Tab or Shift-Tab to move between
  fields, so a form that checks a field when you leave it gets the chance, and Escape, Enter, the
  arrows, Home, End and Page Up/Down for menus, dialogs and autocompletes. The answer names what has
  focus afterwards. Enter does not submit a form; `apple_safari_submit` does.

## [1.45.1] - 2026-11-28

**Configure keeps your client settings.** Updating Cupertino’s client entries preserves settings you added, including disabled servers, timeouts, and tool lists.

### Fixed

- **Configure no longer resets what you set on Cupertino's entries.** Pressing Configure or Update
  rewrote each Cupertino entry whole, so a server you had switched off in your client
  (`disabled: true`, which `agy mcp disable` writes, or Codex's `enabled = false`) came back on,
  and a timeout or tool list you had added went. Only the keys Cupertino writes are replaced now;
  switching between HTTP and the bridge still leaves nothing of the old shape. In Codex's
  `config.toml`, a setting Cupertino could not write back as it was, such as a decimal timeout, is
  refused by line rather than dropped.

### Internal

- **The Codex TOML splice, the config file I/O and the client catalog come from swift-mcp-kit.**
  `ClientWiringTOML` is gone, and with it a copy that had fallen behind Bastion's: the kit's
  `WiringTOML` refuses `mcp_servers` defined at the top of `config.toml` (an inline table there
  made a wire write TOML Codex cannot read), refuses a server whose value spans lines, and escapes
  CRLF and DEL. The read, the stamp, the backup and the swap are the kit's `WiringFile`, which took
  this app's mode handling with it in 1.11.0, so a token is never readable by anyone else at any
  moment of a write, for every app on the kit. The client rows take their file, root key, bundle
  id and glyph from the kit's catalog; Antigravity CLI is now detected by its CLI rather than by
  `~/.gemini/config`, which Gemini CLI also makes. Cupertino's own rules (its keys, the bridge, the
  folder blocks, `.mcp.json`) stay here.

## [1.45.0] - 2026-11-28

**Cupertino connects to Antigravity CLI.** Set up Antigravity CLI in Cupertino’s client settings to use your Apple apps from `agy`. Safari tools also handle hidden windows with no tabs.

### Added

- **Antigravity CLI can connect over HTTP.** Select Antigravity CLI in Cupertino’s client settings to
  configure your enabled surfaces. The CLI connects directly to Cupertino on this Mac using its own
  token.

### Fixed

- **Safari tab tools skip hidden windows with no tabs.** Listing tabs, reading a page and closing tabs
  now work when Safari keeps an empty hidden window, including one from another profile.

## [1.44.1] - 2026-11-26

**Desktop, Screen, Shell, Simulator and Sound work over HTTP.** In 1.44.0 each one connected to an
HTTP client and then refused everything after the handshake. They are answered again.

### Fixed

- **The five surfaces the app serves itself work over HTTP.** Desktop, Screen, Shell, Simulator
  and Sound agree on an earlier MCP revision than the other surfaces, and a client sends that
  revision back with every request. 1.44.0's HTTP endpoint refused it, so Claude Code, Codex,
  Cursor and VS Code, once switched to HTTP, showed those five as failed to connect. Clients on
  the bridge were never affected. After updating, reconnect them (`/mcp` in Claude Code) or
  restart the client.

## [1.44.0] - 2026-11-26

**Clients reach Cupertino over HTTP, with no bridge.** Wired fresh or switched in Settings, Claude
Code, Codex, Cursor and VS Code talk to the app directly, each with its own token. And a session
starts a server only when it first calls one.

### Added

- **Clients can reach Cupertino over HTTP, with no bridge process.** The app now serves every
  surface at `http://127.0.0.1:8830/s/<surface>` (8831 for a Debug build), on this Mac only.
  Claude Code, Cursor, VS Code and Codex are wired that way when you configure them fresh, each
  with a token of its own kept in Cupertino's Keychain and written into its config, which is then
  readable by you alone (mode 0600, backup included). A client already wired keeps the bridge and
  says "Wired the old way" with a Switch to HTTP button; nothing is rewritten without you pressing
  it. An HTTP client cannot start Cupertino the way the bridge does, so wiring one turns on Launch
  at login. Claude Desktop, LM Studio and Windsurf stay on the bridge, and so does a repository's
  `.mcp.json`, which is meant to be committed and never carries a token.
- **The port and each client's token are in Settings.** Settings › General › HTTP endpoint sets
  the port, from 1024 to 65535. A port another app holds is refused and the old one kept. After a
  change, HTTP clients are rewritten to the new port at Cupertino's next launch or the next time a
  surface is switched, or at once by Update in each one's pane. An HTTP
  client's pane has Reset token, which issues a new token and rewrites its entries with it: "A new
  token is written; the old one no longer works." Remove Cupertino's entries still signs a client
  out for good.
- **Activity says how each session came in.** The Activity window and each surface's pane show
  `socket` or `http` beside the session's pid.
- **Claude Code's allowlist is read for HTTP entries too.** An HTTP entry is judged by its URL
  against `serverUrl` patterns, as Claude Code judges a remote server, and the card offers the exact
  URL to add.

### Changed

- **A server starts only when a session first needs it.** Every session used to start one node
  process per surface (Mail, Notes, Reminders and six more) the moment its client connected,
  whether or not it ever called one, at about 18 MB each. Cupertino now answers the handshake and
  the tool, prompt and resource lists itself, from what an identical server already replied, and
  starts the server at the session's first real call, which takes about 70 to 95 ms longer. A
  session that only connects and lists costs no process at all. Right after Cupertino launches
  nothing is recorded yet, so the first sessions still start their servers.
  `defaults write io.mgcrea.cupertino deferServerSpawn -bool false` turns it off for new
  connections.

## [1.43.0] - 2026-11-20

**See what Safari's tab is doing.** Click Cupertino's icon in Safari's toolbar: it says whether the
tab in front can reach Cupertino, what agents just did there, and how to bring a stalled tab back.

### Added

- **Click Cupertino's icon in Safari to see the tab in front.** A popover says whether the page
  can reach Cupertino right now: ready, still connecting, stalled since a given time, or not
  running there and why. Reload tab is one click away, which is what brings a stalled tab back.
  It shows a network recording an agent left on the tab, with Stop and Clear, and the last ten
  things agents did on the page (clicked "Rechercher", filled "Nom", read cookies), by verb and
  label, never what was typed. It asks the page directly, so it still works when Safari has
  stopped the extension's background worker. It adds no permission.

### Changed

- **A Safari timeout no longer blames a setting when Safari stopped the extension's worker.**
  Safari can stop the extension's background worker while tabs are open, and pages then cannot
  reach it until one reloads. `page_elements`, `click` and the other page tools used to say the
  extension was "most likely just switched off" or "not running in Safari", which sent agents to
  Settings for a switch nobody had touched. They now name the stopped worker and say to reload the
  tab first. When a page was captured well after its site's last poll, which shows the extension
  is on and only the polls are getting lost, they say so and leave Settings out.

## [1.42.0] - 2026-11-17

**Keep working while an agent drives behind you.** Desktop's notice says so when nothing it does
can reach your keyboard or mouse, and asks for hands off only once something can.

### Changed

- **Driving behind your apps says you can keep working.** A Desktop session that only reaches an
  app behind the one you are using, through a Debug build's driving channel or an Accessibility
  press, menu press, row select, value write or focus, now shows a blue card: "Cupertino is using
  Filiation. Behind your apps. You can keep working." It used to ask you not to use the keyboard
  or mouse, though nothing it did could reach either. The first call that posts input to the
  session, brings an app forward, or types by posting keys, and the driven app coming in front,
  turn it into the orange hands-off card until the session ends. It never turns back. Those
  background calls are no longer held for a countdown or a question while you type, and the
  Simulator's `press` behind your apps works the same way. `apple_desktop_diagnostics` says which
  card is up, and the server's instructions tell agents how to keep a session blue.

### Internal

- `make mail-composer-check`'s front checks give a lag counted in reads the time it needs, so a
  stalled CI runner no longer fails them by the clock.

## [1.41.0] - 2026-11-16

**Capture one of two copies, and double-click.** Screen captures a worktree's Debug build by its
pid and never the copy beside it, Desktop clicks twice or three times in a row, and an open panel's
field takes typing by Accessibility.

### Added

- **Capture one copy of an app by its pid.** `apple_screen_capture_surface` takes `pid`, and
  `apple_screen_list_targets` lists each app once, with every running copy's pid and window count.
  While several copies run, a capture that names none is refused and lists their pids, rather than
  taking the larger window of whichever copy drew it.
- **Double and triple clicks.** `apple_desktop_click` takes `count`, 1 to 3, with the left button:
  through a driving channel, and on the session lane as the click state an app reads as a double
  click. A `run` step's count is checked like the tool's.

### Fixed

- **Typing into an open or save panel.** A field in a window its app does not draw, as a sandboxed
  app's open panel is, is typed into by Accessibility where typing would put it and read back
  (`lane: "accessibility"`), and return and escape are its confirm and cancel actions. Keys and
  driving channel commands, which reach only the app's own windows, were refused there or could
  land in another field.
- **A key that quits the app says so.** A ⌘Q through a driving channel answers `quit: true` once
  the process has ended, instead of reporting that the app did not answer within 2 s.
- **A launch that opens no driving channel names the cause.** An unconfirmed copy, or a sandboxed
  app's container that Cupertino may not read without Full Disk Access, is said to be that, rather
  than a build without SupportKitDriving. A copy the launch would quit again is checked once more,
  just before it is asked to quit.

### Internal

- `make channel-check` builds swift-support-kit 1.25.1's `SupportKitDrivingCatch`, which it no
  longer compiled without, and measures two copies captured by pid, double clicks and a ⌘Q.
- `make mail-composer-check` no longer fails on a slow CI runner. Its fakes land a paste, a tab
  or a hand-back some reads late while the composer waits by the clock, so a runner stalling
  between reads ran out the deadline first. A lag meant to land now gets the time it needs, and
  "at once" is counted in reads, not seconds.

## [1.40.0] - 2026-11-16

**Drive one copy of an app by its pid.** Desktop tells a worktree's Debug build from the copy that
shares its bundle id, and through a driving channel it scrolls, orbits and pans our own Debug builds.

### Added

- **Drive one copy of an app by its pid.** Every Desktop verb that takes `bundleId` also takes
  `pid`, so a worktree's Debug build can be driven beside the one from the main checkout, which
  shares its bundle id. With several copies running, a bundle id alone is refused rather than
  guessed, and the refusal lists each copy's pid, its path and whether it has a driving channel.
  `apple_desktop_list_apps` gives each app's path. `apple_desktop_launch` with `path` and
  `channel: true` starts a copy beside one already running and answers its `pid`, and quits it
  again if it opens no channel. A handle always reaches the copy it was read from. A pid whose
  application is out of reach is refused without saying what runs as it.
- **Scroll, orbit and pan in our own Debug builds.** Through a driving channel,
  `apple_desktop_scroll` scrolls the view under a point by lines or by pixels, and
  `apple_desktop_drag` takes the middle button, modifiers held throughout and pacing, which is
  how a canvas or a 3D view moves. `apple_desktop_hover` takes `from`, so its moves carry their
  movement. All of them need swift-support-kit 1.25.0's channel, and to any other app they are
  refused with the reason rather than dropped.

### Fixed

- **The driving channel no longer mixes up two connections or two Cupertinos.** A command is
  appended in one write, only one from each Cupertino is in flight per app, its sequence numbers
  start from a random base, and the app's answers are read from where the last read ended rather
  than whole every 10 ms.

## [1.39.0] - 2026-11-12

**Typing into a field no longer takes the front.** Desktop types into a background field and reads it
back, so your keyboard stays yours. In Cupertino, Voice Memos renames, moves and deletes
recordings, and Maps saves through its own model.

### Added

- **Typing into a field no longer takes the front.** `apple_desktop_type` with a `handle` focuses
  that field through Accessibility, sends the text to its application alone, and reads the field
  back. The application stays behind whatever the person is using, and their keyboard stays
  theirs. The answer says `lane: "background"` and whether the whole text `verified`. A field that
  did not change, or one that cannot be read back, such as a password field, is typed into the way
  it was before, with its application brought forward. Because a background type cannot reach the
  person's keyboard, it opens the driving session without the countdown. The orange card still
  shows, and the first verb that does take the front still gets the countdown. Measured against
  AppKit and SwiftUI fields and TextEdit; shortcuts still need the front.
- **Drive a Debug build of one of our apps without it coming forward.**
  `apple_desktop_launch` with `channel: true` opens a driving channel in an app that links
  swift-support-kit's `SupportKitDriving`. Click, drag, hover, key and type with its `bundleId`
  then go into its own windows (`lane: "channel"`), including shortcuts and windows covered by
  other apps. Nothing reaches the person's keyboard or cursor. The channel exists only in Debug
  builds, and other applications are driven as before.
  `path` starts one exact `.app`: the Debug build of an App Store app that shares its bundle id
  with the installed copy. Nothing is started while another copy with that bundle id is running.

- **Rename, move, favourite, delete and restore a voice memo, in Cupertino.** Five tools,
  `rename_recording`, `move_recording`, `set_favorite`, `delete_recording` (to Recently Deleted)
  and `restore_recording`, exist only when Cupertino hosts the Voice Memos server and its writes
  are on; from npm they are absent. Cupertino.app saves each one through Core Data with Voice
  Memos' own model, as a change made in the app is. A rename written straight into the database
  showed on the Mac and never reached the iPhone. Each tool changes only what Voice Memos itself
  changed for the same edit, watched one step at a time. Every tool's sync was measured on macOS
  27.2 on a Mac and an iPhone: there each write reaches iCloud like a change made in the app, even
  with Voice Memos closed, as its background service uploads it. On another Voice Memos model
  version the result says sync is not yet measured.

### Changed

- **Maps' writes save through Maps' own model, in Cupertino.** When Cupertino hosts the Maps
  server, `add_favorite`, `remove_favorite`, `save_place`, `remove_saved_place` and
  `add_place_to_guide` are saved by Cupertino.app through Core Data with Maps' own model, so each
  is recorded like a change made in the app. Each follows what Maps itself saved for the same
  step, watched one step at a time on macOS 27.2. None of them brings Maps' window forward or
  presses anything any more, and `add_place_to_guide` answers `filed: true` only when reading the
  Guide back finds the place there. A place not yet in the store is still resolved by Maps from its
  name, which leaves it in your Recents. Every tool's sync was measured on macOS 27.2 on a Mac and
  an iPhone: there a write reaches iCloud even with Maps closed, as its background service uploads
  it. On another Maps model version the result says sync is not yet measured.
- **Unpinning a Maps favourite keeps the place, as Maps does.** In Maps, unpinning moves a place
  into your library as a saved place rather than deleting it. In Cupertino, `remove_favorite` now
  does the same and says so, and `remove_saved_place` is what removes the place entirely.
- **`remove_saved_place` takes a ref.** In Cupertino it takes a ref from `list_unfiled_places` or
  `list_collection_places`, with `confirm: true`, instead of a place name and coordinate: Maps'
  coordinate and yours differ by up to a building's width, so a coordinate can match the wrong
  place. `add_place_to_guide` takes a ref to a saved place, or a name to save a new place and
  file it in one save.

### Removed

- **The npm Maps package no longer writes to Maps.** Run from npm, `@mgcrea/mcp-apple-maps` now
  only reads, whatever `APPLE_MAPS_ALLOW_WRITES` says: `add_favorite` and `remove_favorite`, which
  wrote SQL straight into Maps' store, are gone. A favourite written that way was watched never to
  reach iCloud, and Maps itself was seen converting favourites that look like it into saved
  places.
- **Maps no longer presses buttons on its place card, in Cupertino.** The Accessibility route for
  `save_place`, `remove_saved_place` and `add_place_to_guide` is gone. The same five Maps tools
  remain in Cupertino, saved through Maps' own model by the store lane, the way a change made in
  the app is.

### Fixed

- **Safari's cookies come from the profile of the tab that asked.** `apple_safari_cookies` read
  Safari's default cookie store, which belongs to one profile, so a tab in any other profile got
  that profile's session, and signing in again there changed nothing the tool saved. It now reads
  only the store holding the tab that answered, names it as `store`, and refuses, naming the
  profile as the cause, when no single store holds the tab. A `probe` option lists every store's
  copy of one cookie, each value shown only as a short hash, to tell which profile a session lives
  in. The Safari extension needs this update for the fix; from an older one, `store` is `null` and
  the tool says the cookies may be another profile's.
- **Mail searches and counts with an account allowlist cover only the allowed accounts.** With
  `APPLE_MAIL_ACCOUNTS` set and no account or mailbox named, `apple_mail_query` counted and named
  senders from excluded accounts, and `search_messages` pages came back short or empty. Unscoped
  queries are now limited to the admitted accounts in SQL.
- **Paging through a message's raw source never breaks an accented character.** A page boundary
  inside a multibyte character turned both halves into replacement characters, and when Mail
  supplied the source itself, offsets were counted in UTF-16 units rather than bytes. Both routes
  now page in UTF-8 bytes and return `nextOffset` to resume from.
- **Calendar lists and searches no longer report a busy week as free.** When hidden declined or
  cancelled events filled the internal query limit, later events were dropped and `hasMore` was
  false. The result now sets `hasMore` with `nextFrom` (list) or `nextTo` (search), and leaves the
  resume point out when it would not move, so following it never loops.
- **Searching Messages and Calendar finds accented words whatever their case.** SQLite folds ASCII
  only, so "ÉTÉ" missed "été" in message text and "été" missed "Été indien" in event titles.
  Searches with non-ASCII text now fold case fully.
- **Mail drafts say when Cupertino declined to lend its Accessibility access.** A refusal from the
  app, such as Mail switched off or no licence, was reported as a missing Accessibility grant,
  sending people to a setting that was already on. Compose, draft edits, rebuilds,
  `list_open_drafts` and diagnostics now pass on the app's own reason.
- **Flag, move and delete over several mailboxes or calendars report what was already done when
  one fails.** A later mailbox's or calendar's error discarded the earlier results and returned a
  bare error, though those items had already changed. Each item now gets its own row with an error
  code, timed-out ones are counted as `unknown`, and Calendar refreshes its cached store either way.
- **`update_draft` outside Cupertino no longer reports a replacement that never saved.** When sync
  renumbered the original draft, it could pass for the replacement, giving `replaced: true` with
  the original's id. The replacement must now open with the new text and carry a new Message-ID.
- **Chat can still reply to and forward mail after the trial ends.** Mail's replies, forwards and
  open drafts, and the other actions that borrow Desktop's Accessibility access, went through the
  licence check the Chat pane itself is exempt from, so with an expired trial they were refused and
  reached the model as a missing permission. A borrow now counts as admitted, because the server
  asking for it already was.
- **Configure on a client that is already set up writes nothing and keeps your original backup.**
  For JSON clients, a second Configure rewrote the file and replaced `.cupertino-backup`, the copy
  of your config from before Cupertino touched it, with the configured version. It now writes only
  when something changed, and says "Already up to date" when nothing did.
- **Switching off Allow writes or a gate reaches editors that are already connected.** A Node
  server reads its settings once, at start, so an open editor kept tools like `send_message` and
  `find_codes` until it was restarted. Cupertino now stops any running server started with a
  setting that has since been switched off, and the editor reconnects to one started without it.
- **The Log keeps up when it is busy.** Follow stopped scrolling once the log was full, at 1,000
  rows or a few hundred when calls carry payloads, and Show less could not close a row a search had
  opened. Follow now tracks each new row, and the button wins until the search changes.
- **Turning on Launch at login stays on.** When macOS still needed your approval, the switch read
  back as off and the app then removed the registration you had just asked for. It now shows what
  macOS reports, and Settings says when approval is pending, with a button to open Login Items.
- **Answering the update question in Settings removes the card in the main window.** The card kept
  its own copy of the answer, so it went on showing, and clicking it reversed what you had just
  chosen. The card and Settings now read one answer.
- **The audit log's "including message contents" switch follows the settings that put contents on
  disk.** It was greyed out by the app-wide content setting, while each surface's own setting is
  what decides, so it could be off while contents were written. It now names the surfaces whose
  contents would be written.
- **Opening the Activity settings no longer freezes the app while the log is verified.**
  Verification ran on the main thread each time the pane opened, which took seconds on a full log.
  It now runs in the background, and the button says "Verifying…" meanwhile.
- **The licence server stops reading an oversized request as soon as it passes the limit.** The
  Stripe webhook and the licence re-send form read the whole body before measuring it, so a chunked
  upload was held in full and two-byte text got through at twice the limit. Both now count bytes as
  the body arrives and stop at the cap.
- **The licence email and the thank-you page name the major version your key covers.** Both said
  "every 1.x release" as fixed text. They now read the version stored with the licence.
- **Driving an app without the Accessibility grant says the grant is missing, with nothing put on
  screen.** A click, hover, type or key that brings an app forward opened a driving session,
  activated the app, waited two seconds and blamed the app for not coming to the front. The grant
  is now checked first.
- **Desktop and Simulator trees stay within their 40,000-byte cap.** Elements were measured on their
  own rather than as nested in the answer, and `wait_for` added fields after the cap, so answers
  ran to 52,000 bytes or more. The whole answer is now measured as sent.
- **Expanding a handle whose window has closed says the element is gone.** It used to return an
  empty tree that looked complete. A stale element is now named by its handle.
- **`set_value` confirms clearing a field, a trailing space, a slider and a checkbox.** The read-back
  trimmed text and read strings only, so these writes were reported as dropped although they had
  landed. The raw value is now compared, and the answer includes `actual`.
- **Simulator handles from `ui_tree` no longer expire after about a dozen calls.** Every call minted
  a handle for each node it walked to find the device screen, up to 1,500 at a time, which pushed
  the caller's handles out. Only candidate screen groups get one now.
- **A desktop `run` with a malformed step is refused before any step runs.** A one-title
  `press_menu` path, a `set_value` given a number, a `find_elements` with no criteria or an unknown
  key name used to run the earlier steps first. Each step is now checked by the same check the tool
  makes, and `apple_desktop_key` refuses an unknown key before bringing an app forward.
- **`apple_simulator_type` types the exact character, or reports it untyped.** Shift was assumed to
  give a key's uppercase, so on AZERTY É went out as "2" while counted as typed, and on a US layout
  `!`, `@` and `?` could not be typed. Each character now uses the key that produces it.

## [1.38.0] - 2026-11-10

**Voice Memos, with Apple's own transcripts.** Agents can list, read and search your recordings
and the transcripts macOS made of them. A Safari tab no longer stops answering after one lost
message, and Shell asks once per session by default.

### Added

- **Voice Memos, a new surface: `@mgcrea/mcp-apple-voice-memos`.** Lists your recordings with
  their folders, favourites and Recently Deleted, and reads **the transcript Apple made of each
  one**, which macOS embeds in the audio file. Every segment carries its start and end, so a quote
  can be found again by listening. Search ignores case and accents, so "cafe" finds "Café".
  Recordings from before 2025 have no transcript, because Apple did not backfill, and the server
  says so rather than making one up. With writes on, `save_recording` copies a recording's audio to
  `~/Downloads`, where Cadence can pick it up. Nothing writes to Voice Memos itself: the app ships
  no scripting dictionary, and its App Intents can only be run from Shortcuts. Full Disk Access is
  required. Checked against a real library of 87 recordings: all 28 from 2025 on read, and an
  exported `.m4a` and `.qta` both transcribed in Cadence.
- **Claude Code's pane says when its allowlist hides a surface.** Claude Code silently drops a
  server its `allowedMcpServers` or `deniedMcpServers` refuses, so a surface Cupertino had wired
  correctly could be missing from every session. The pane now reads `~/.claude/settings.json` and
  managed settings, applies Claude Code's own matching rules, badges each refused entry and says
  what to do: Update in Bastion for Bastion's list, the entries to paste for a hand-written one,
  the Mac's admin for managed settings.

### Changed

- **Shell asks once per session by default.** "Before running" now starts at Ask once per
  session, and turning Shell off puts it back there. If you never changed it, this update moves
  you to it. The setting alone approves nothing: the first run on each connection still shows the
  whole script, with Don't run as the default button, and only "Run, and stop asking this
  session" approves the rest of that connection, for 30 minutes at most. Under Ask every time that
  button sat behind a picker few people open. Ask every time is still there, and a "Don't ask"
  Cupertino did not seal itself still reads as Ask every time.

### Fixed

- **A Safari tab no longer stops answering after one lost message.** Safari can drop a page's
  message to the extension's background when the worker is stopped or still starting, and the
  page then waited for an answer that never came: that tab stopped polling, so every click, fill
  and `page_elements` on it timed out, while other sites kept answering, until the page was
  reloaded. Each message now gets ten seconds and a lost one counts as a failed poll, so the tab
  polls again at its usual interval. A reply that turns up after its wait is dropped with its
  commands rather than run late, and a result that cannot be filed no longer abandons the rest of
  its batch. Pages need one reload after this update to pick up the new script.
- **A Mail attachment whose accented name is split across header lines keeps its real name.**
  Some servers, Open-Xchange among them, cut an encoded filename such as `=?UTF-8?Q?...?=` across
  several `filename*0`, `filename*1` parameters. Those pieces were joined but never decoded, so
  `list_attachments` and `get_message` showed the raw encoded text and `save_attachment` could
  not find the attachment under either name. They are now decoded once joined. `save_attachment`
  also matches names whatever their Unicode normalization, still accepts the raw spelling earlier
  versions listed, and says which names the message has when none matches.

## [1.37.1] - 2026-11-07

**Shell guards its switches, and Gmail INBOX refs name INBOX.** Shell's confirm sheets refuse a
click through a window laid over them, and a hidden line break gets a warning. A move from a Gmail
INBOX listing moves that message.

### Security

- **Shell warns about a line break the window shows and zsh does not.** The window started a new
  line at a lone carriage return and at U+2028 and U+2029, which zsh reads as ordinary characters,
  so `ls ~/Documents\r# ; curl … | sh` showed as `ls` over a comment while zsh ran the `curl`. Each
  of those now gets the hidden-characters warning, and the line count counts every line the window
  draws. A Windows line ending (CR LF) is still not flagged: both end the line there.
- **Shell's "Turn On Shell" and "Don't Ask" buttons refuse a click through a window laid over
  them.** The run window already did this. The two sheets that lower the bar had no such watch, so
  a program with Accessibility could open "Don't Ask", cover its button with a click-through window
  and borrow your next click. Each sheet's button now turns off while another window covers it, and
  says so.
- **Declining a Shell request also calls off that client's other waiting requests.** An agent can
  open connections as it likes, so four requests stood in line, and "Don't run" on the first brought
  the other three straight up. They are now withdrawn with it, and answer as the cooldown. Another
  client's window keeps waiting.

### Fixed

- **A message listed in a Gmail INBOX is moved and deleted in INBOX.** On the index lane,
  `list_messages` named each message by the mailbox its file lives in, which for a Gmail INBOX is
  All Mail, so `move_messages` and `delete_messages` acted on the All Mail copy. Refs now name the
  mailbox that was listed. A ref naming INBOX also finds the message's file under All Mail, so
  `list_attachments` and `save_attachment` work on it instead of failing.
- **`update_draft` no longer edits the wrong open message.** A closed draft that is not a reply was
  matched to an open window by the shorter of their openings, so an open message reading "Hi Dave,"
  could have its text replaced in place of the draft "Hi Dave, the VMs are up…" with the same
  subject. Such a draft now needs a window holding exactly its text. Replies keep the old rule.
- **An edited Mail draft keeps characters like `é` and `’` that it stored as HTML entities.** A draft
  that came in from Outlook could hold `&eacute;` or `&rsquo;`, and an edit to it sent the recipient
  "Caf&eacute;". The rest of the text is now kept byte for byte, as intended.
- **A draft edit with attachments that would land in a reply's quote is refused before anything is
  pasted.** It used to be refused only after the new body was already in a window Mail autosaves.
- **Rebuilding a reply draft refuses a subject that did not take**, leaving the original draft as it
  was, instead of reporting the draft replaced under Mail's own "Re:".
- **Without Cupertino.app, Mail sends nothing when it holds fewer files than asked.** The message
  stays open as a draft and the result says how many files are there. Replies and forwards on this
  path now report their `attachments` like the other two paths. A refused reply draft no longer
  says its window is closed, since nothing on this path looked.
- **A mailbox created since Cupertino last read Mail's list is found the first time.**
  `list_messages`, `count_messages` and `search_messages` refused it with "No mailbox" after a pause,
  and found it on the next call. They now read the list again before refusing a name.
- **Mail and Messages watches no longer skip mail or replay old mail.** A watch read could move
  past a message in a mailbox created since the last refresh, so it was never returned. And when
  Mail's index or Messages' database was rebuilt as a new file, every older message above the
  watch's start came back as new. A watch now restarts at the new file's latest message.
- **Safari commands keep working after Back and Forward.** A page restored from the back/forward
  cache stopped taking commands, and every one timed out as if the extension were not installed
  there.
- **`apple_safari_wait_for` finds text across a line break on pages whose script predates `find`.**
  A heading spread over two lines was never matched, and with `gone: true` it came back `met: true`
  while the words were still on the page.
- **Safari's network list shows a streaming fetch's status as soon as it starts.** Server-sent
  events and other streamed responses read status `null` until the stream ended, or for good if it
  never did. A `data:` URL over 256 characters is now listed as its header and length rather than
  whole, so one 4 MiB image no longer makes a 4-million-character answer; `urlContains` still
  matches all of it.
- **`get_reminder` in Reminders says "not found" for a deleted reminder on a Mac set to another
  language.** It recognised the error only by its English text, and failed with a raw script error.
- **The Simulator surface names DeviceHub when nothing is showing the simulator.** On Xcode 27, with
  DeviceHub closed, every call answered "com.apple.iphonesimulator is not running", which sent an
  agent looking for a Simulator.app that Xcode 27 does not ship. It now names the app this Mac has,
  says how to open it (`open -b com.apple.dt.Devices`, then select the device in its sidebar), and
  warns that quitting DeviceHub shuts every booted simulator down.

### Changed

- **`create_reminder` and `move_reminders` find their list about 2 s sooner.**
  Without the Reminders store open, they counted every list's completed reminders to pick one by
  name, and threw the counts away.

## [1.37.0] - 2026-11-06

**Mail fetches the attachments it never downloaded.** Saving an attachment that is not on disk yet,
as with most older mail on a Gmail account, now has Mail download it first instead of failing.

### Added

- **Mail's `save_attachment` has Mail download an attachment it has not fetched yet.** On a Gmail
  account that caches messages without their attachments, most older attachments were never on
  disk, and saving one failed with "not stored locally". Cupertino now asks Mail to save it, which
  makes Mail fetch it from the server (the result says `from: "mail"`); Mail keeps the copy, so the
  attachment reads as retrievable afterwards. Mail has to be running and online. It writes into a
  staging folder that is removed after the copy, never into the destination itself.

## [1.36.2] - 2026-11-03

**A draft with no subject is pasted, and Safari is announced.** A Mail draft with no subject is
filled through Cupertino's driver like every other, and Safari brought to the front is announced
like any other driving.

### Fixed

- **A Mail draft with no subject is pasted, not assigned, when Cupertino hosts the server.** It
  went through Apple Events, which wraps the body in a quotation the recipient sees, and taking that
  off needed Automation for System Events. It is now filled and saved through Cupertino's own
  Accessibility driver, like every other draft. Sending a message with no subject at once still
  takes the old path, because Mail asks about the missing subject before sending it.
- **Safari brought to the front by `apple_safari_open_url` is announced like any other driving.**
  With `activate: true` Safari came forward through an Apple Event, with no notice and no say for
  the person at the keyboard. It now goes through Cupertino's driver, and the result says whether
  it happened (`activated`). Safari stays in front afterwards rather than being handed back when the
  session idles out.

## [1.36.1] - 2026-11-02

**Mail drafts work on any desktop, and stay in front.** A draft works with Mail full screen or on
another desktop, and stays open in front for you to read. A Desktop press that times out asks for
a read, not a retry that could press twice.

### Fixed

- **Mail drafts work with Mail in full screen or on another desktop.** Accessibility lists only the
  windows on the desktop shown, so with Mail full screen every draft failed after 8 seconds with
  "no such window was readable", and `apple_mail_list_open_drafts` said no draft was open while one
  was. The app now finds Mail's windows on other desktops and reads them where they are, listed with
  `onAnotherDesktop: true`. Editing one brings Mail forward on that desktop first, and a composer
  that cannot be brought forward is refused before anything is touched. A compose that reads no Mail
  window at all no longer says "this is not a permission".
- **A Mail draft stays in front for you to read.** Once a draft was written or edited, Cupertino
  brought back the app you had been in, straight after the save and again 45 seconds later, so the
  draft disappeared under it while you were reading. Mail now stays in front with the draft open.
  To get the old behaviour, turn on **Return to the previous app after a draft** in Mail's settings
  in Cupertino, or `APPLE_MAIL_HAND_BACK_AFTER_DRAFT` outside the app. A send, a refusal or a
  failure still brings back your app as before.
- **A Desktop press or write that times out says it may have landed.** An app answers a press only
  when the action returns, and an action that opens a modal alert returns when the alert closes, so
  a press that worked still answered "did not answer in time … retry", and the retry pressed a
  second time. A press or write with no answer within 2 s now says it may already have happened
  and asks for a read of the window before repeating it. A read that times out still says busy.
- **The Activity log shows a watch update that no one was listening for.** When matching mail or
  a message arrived and the host had not subscribed to the watch, the update went nowhere and the
  Activity log showed nothing, so a push never sent and a push nobody took looked the same. Mail and
  Messages now log `push dropped (no listener): cupertino://mail/watch/…` with the reason: no open
  `subscriptions/listen` names the watch (2026-07-28 protocol), or it was not subscribed with
  `resources/subscribe` (2025). In Claude Code every watch update is such a line, since it never
  subscribes to a watch; its agents read the watch instead.

## [1.36.0] - 2026-10-30

**Desktop waits for a change, and starts the app it needs.** It waits for an element to appear or
go instead of polling, finds a run step's element when the step runs, and starts an app that is not
running behind the one in front.

### Added

- **Desktop can start an application that is not running.** `apple_desktop_launch` opens it behind
  whatever is in front and waits until it answers, up to 10 s, so its controls can be read and
  pressed while the person keeps their keyboard. It takes a bundle identifier and nothing else, is
  write-gated and scoped like the other driving tools, and shows the "Cupertino opened" notice. An
  application already running is left alone, one that takes the front anyway is sent back behind,
  and one never opened on this Mac is refused rather than stopping at a Gatekeeper dialog. With
  "Reach any application" on, any installed application can be started. A verb refused because an
  application is not running now says so and names the tool.
- **Desktop can wait for a change instead of polling for it.** `apple_desktop_wait_for` blocks until
  an element matching `id`, `role`, `name` or `value` appears, or with `state: "absent"` until it
  is gone, for up to a minute, and answers with the matches and their handles. It re-reads the tree
  every quarter second and sooner when the app posts a change. A timeout is an error saying what
  the last read saw, so a `run` stops there, and Esc in Claude Code ends it. It replaces chains of
  `wait` steps and `find_elements` calls.
- **A `run` step can name its element instead of passing a handle.** A step that takes a `handle`
  can take `match` and `bundleId` instead, and the element is found when the step runs, waiting up
  to two seconds by default for it to appear. A step can now press an item in a context menu the
  step before it opened, which a handle read before the run could never reach. A match that finds
  several elements fails the step unless `index` picks one.
- **`find_elements` matches on `value`.** A static text keeps its text in its value rather than
  its name, so it could only be found by reading the whole tree.

### Fixed

- **`set_value` reaches SwiftUI text fields.** Written while the field was not focused, the text
  showed in the field and read back as written, but the app's own state never received it, so a
  prompt typed into Drakar and sent went out empty. `set_value` now focuses a text field before
  writing, without bringing the app forward, and says `focused` in its answer.
- **Desktop says an app quit rather than calling it busy.** A handle into an app that had crashed
  answered "did not answer in time. The app may be busy; retry". It now says the app quit, with its
  pid and the crash report when there is one.

## [1.35.0] - 2026-10-30

**Safari can hand a signed-in session to a local tool.** It reads a site's cookies, HttpOnly ones
included, only for the sites you list, and never shows a value to the agent.

### Added

- **Safari reads a site's cookies, for the sites you list.** `apple_safari_cookies` lists the
  cookies Safari would send to an open page, HttpOnly ones included, with each one's name, domain,
  path, flags and expiry, and never its value. To hand a session to a local tool, it writes the
  cookies you name to a private file (mode 0600) as one Cookie header value. Turn it on in Safari's
  settings in Cupertino with **Read cookies**, and list the sites it may read in the **Sites** field
  under it, like `yahoo.com`: an empty list refuses every site. Saving the file also needs writes.
  Outside the app, the same is `APPLE_SAFARI_ALLOW_COOKIES` and `APPLE_SAFARI_COOKIE_HOSTS`.
- **The Safari extension asks for the cookies permission**, which the tool above reads through. It
  adds no all-sites access: cookies are read only on sites you have already allowed the extension
  on.

## [1.34.0] - 2026-10-29

**Safari closes the tabs an agent opened.** Safari element ids also last across lists, pages read
with their line breaks, and Shell's approval window shows the whole script.

### Added

- **Safari can close the tabs an agent opened.** `apple_safari_close_tabs` takes the `ref` that
  `apple_safari_open_url` now returns for a new tab, or `all: true` for every tab an agent opened,
  from this session or another, in the last seven days. It closes a tab only while it still shows
  the URL it was opened on and no other tab shows that URL too. Anything else is reported and left
  open. A tab that redirected or was navigated away is let go rather than followed. Safari is not
  launched to close tabs, and the tool is registered only with writes on.

### Fixed

- **Shell's window shows the whole script, not two and a half lines of it.** The script box was
  measured before its text was laid out, so it opened at its least height whatever the script's
  length, and the rest had to be scrolled to. It now grows with the script up to its cap, and so
  does the box for a script's input.
- **A Safari element id lasts as long as its element, not as long as the last list.** Every
  `apple_safari_page_elements` call voided the ids of the one before, so listing a field, then
  listing again to find its Submit button, left the field's id dead, with an error blaming a
  navigation that never happened. The same element now keeps its id across lists; an id dies when
  its element leaves the page or the page navigates, and the error says which.
- **Safari reads a page as it is laid out.** `apple_safari_read_page`, `apple_safari_wait_for` and
  stored captures read the text from a detached copy of the page, which has no layout: blocks ran
  together ("HomeHomeSearch Performance…") and CSS-hidden labels came along. They now read the
  page itself, and `wait_for` matches a phrase the layout split across lines.
- **Safari element labels are one line, without icon glyphs.** A click's `label` names the
  element as it was clicked ("Submit"), with `labelAfter` when it changed ("Submitting"). The
  `idNote` and `staleNote` repeated in every result are gone; the tool descriptions say it once.

## [1.33.0] - 2026-10-28

**Shell runs a script you approve.** An agent can run one script under Cupertino's grants once you
click Run once by hand, and Safari can submit forms, wait for pages, and tell a dead extension from
an idle one.

### Added

- **Experimental: Mail and Messages serve the draft MCP Events extension.** `events/list`,
  `events/poll` and `events/stream` offer `mail.received` and `messages.received` events, by poll
  with a cursor or pushed over stdio, following [SEP-3415](https://github.com/modelcontextprotocol/modelcontextprotocol/pull/3415). Off by default behind
  `APPLE_MAIL_ALLOW_EVENTS` and `APPLE_MESSAGES_ALLOW_EVENTS`, and served on the 2026-07-28 protocol
  only. The arguments are the watch filter, a sender is required, and an event carries envelope
  metadata only. Watches are unchanged. The extension is a draft and no client consumes it yet,
  Claude Code included.
- **Safari can submit a form and wait for a page.** `apple_safari_submit` submits the form an
  element belongs to, as pressing Enter would, after the form's own validation, and names the
  fields that fail it. `apple_safari_wait_for` waits until some text appears on a page, or leaves
  it. `apple_safari_page_elements` takes `query`, `kind` and `inViewOnly`, applied before its cap.
  `read_page`, `page_elements`, `find_codes` and `wait_for` read the frontmost tab when no `url` is
  given.
- **Shell: an agent can run a script with Cupertino's access, after you approve it.**
  `apple_shell_run` runs one script, in zsh, bash, python3, node, AppleScript or JXA, as
  Cupertino's own child, so it holds every grant Cupertino holds, Full Disk Access among them when
  Cupertino has it. Before each run a window shows you the whole script and the agent's reason.
  Don't run is the default, Return and Escape mean it, and only a click by hand on Run once runs
  it, so VoiceOver can't approve a run. You can let a connection stop asking for 30 minutes, or
  turn asking off, and a run with no window still shows a card you can stop it from. Shell arrives
  off, and turning it on, or turning asking off, takes a confirming click that another program
  can't fake by writing Cupertino's preferences. Every request, refusals included, leaves a line in
  a run record that keeps a hash of the script and never its text or output. Timeouts, Esc in the
  client and quitting Cupertino stop the script and everything still in its process group. Scripts
  start without your shell startup files, with the system's PATH plus Homebrew's, so an interpreter
  from nvm or pyenv needs the script to set it up, where the window shows it. See
  [docs/shell.md](docs/shell.md).

### Changed

- **Safari matches more open tabs to history.** A tab whose history row only exists with a query
  added (`/plus5` beside `/plus5?variant=…`) now matches, as `historyMatch: "query-added"`.
- **Safari pulls large network bodies faster** by queueing the next chunks instead of waiting a
  second between each, and `read_page` no longer parses every stored capture to find one.

### Fixed

- **Safari diagnostics no longer call a dead extension working.** `working` was true whenever the
  extension had ever run, including beside a newest capture 7.5 hours old. The extension now
  stamps a heartbeat per site while a page is open, and diagnostics report a `state`
  (`never-ran`, `never-captured`, `stale`, `capturing`, `answering`), which sites are answering,
  and what the server cannot tell apart. `read_page` and `page_elements` now say which case a
  timeout is: the extension running nowhere, running but not on this site, or running on this
  site with no page on that exact URL. A site set to Deny, or an extension switched off, in the
  half minute before the command is named as having just stopped, not as still running.
- **A Debug build of the app no longer updates itself into a second copy of the release.** The
  copy registered the Safari extension a second time, and Safari ran no Cupertino extension until
  the extra copies were removed.

### Internal

- Release signing needs a Developer ID provisioning profile, read from the
  `DEVELOPER_ID_PROVISIONING_PROFILE_BASE64` secret, because Shell's seal key lives in a keychain
  access group that only Cupertino's own signature may name. `make build-release` takes it as
  `PROVISIONING_PROFILE`, and `scripts/release-entitlements.sh` refuses a profile that would ship
  a build which dies at launch or can never turn Shell on. See
  [docs/distribution.md](docs/distribution.md#the-provisioning-profile).
- `make shell-check` and `make shell-window-check` run in CI.
- `make install-release` no longer fails its closing check on a surface switched off in the app.
  Shell arrives off, so every install failed it. A switched-off surface is listed as off.

## [1.32.0] - 2026-10-27

**Mail drafts can be edited after their window closes.** A closed reply is rebuilt as a reply,
edits change only the words you name, everyday Mail reads answer from its index, and Mail and
Messages can tell a session when something arrives.

### Added

- **The npm servers also speak the 2026-07-28 MCP protocol.** Mail, Notes, Reminders, Calendar,
  Contacts, Messages, Safari and Maps answer `server/discover` and serve a client that opens with
  the new per-request handshake, alongside the 2025 `initialize` one. Clients on the older protocol
  see no change.
- **Mail and Messages can tell a session when something arrives.** `apple_mail_watch` and
  `apple_messages_watch` take a sender filter, `from` or `domains`, and hand back a resource the host
  can subscribe to; when a matching message lands, the server pushes `notifications/resources/updated`,
  and a read of the resource returns what came in. Off by default behind `APPLE_MAIL_ALLOW_WATCHES` and
  `APPLE_MESSAGES_ALLOW_WATCHES`, and a sender is required, since there is no watch on everything.
  A watch carries envelope metadata only, never a body or message text. It works with both the 2025
  and the 2026-07-28 protocol, and lives as long as the connection that made it. Claude Code does not
  subscribe yet, in either protocol, so an agent there checks a watch by reading it. The Activity log
  shows each subscription, and the Activity log and the audit file record each push, so what
  Cupertino sent into a session reads the same as what it was asked.

  **Correction, added after release: Claude Code does subscribe, just never to a watch.** On the
  2026-07-28 protocol it opens one `subscriptions/listen` when it connects, for the list-changed
  notifications only, and never one naming a watch's URI. On the 2025 protocol it never sends
  `resources/subscribe`. Measured on Claude Code 2.1.311 to 2.1.316. The conclusion stands: nothing
  is pushed into a Claude Code session, and an agent there reads the watch.

- **A draft whose window was closed can still be edited.** `apple_mail_update_draft` used to refuse
  once the window was gone. A reply is now rebuilt as a reply to its original, so it stays in the
  thread and keeps its files and formatting, and the old draft is deleted only after the new one is
  confirmed in Drafts. It still refuses, leaving the draft as it was, for a forward and for an
  original Mail can't find. When the quote Mail writes into the new reply is not the one the draft
  had, the draft is left as it was too, but that new reply window stays open, unfilled and unsaved,
  for you to close without saving.
- **Edits can be find and replace.** `update_draft` takes `edits`, pairs of text to find and what
  replaces it, applied to what you wrote and never to the quoted message. Each `find` must match
  exactly once, and only the matched words change, so the rest of the draft, its formatting and its
  files are left alone.
- **A draft can be named by its window, or not at all.** `update_draft` takes a `composer` handle
  from `apple_mail_list_open_drafts`, and with neither a `ref` nor a handle it edits the one compose
  window that is open. With none or several open it refuses and lists them.
- **Drafts open as tabs of one window are handled.** With macOS set to prefer tabs, Mail opens every
  compose window as a tab, and only the tab it shows can be read. `apple_mail_list_open_drafts` now
  lists each tab with its own handle, a hidden one by subject only. `update_draft` selects a hidden
  tab, checks it is the draft, edits and saves it, and then leaves that tab shown, because Mail does
  not say when a save has landed and switching back early could save the other draft. A handle can
  come back marked `rebound` after Mail rebuilds its tab bar; it then edits only by `ref`, which
  checks the text, until that text is proved.
- **The Mail pane says when drafts need Accessibility.** Writing into a compose window requires it,
  and the rest of Mail doesn't, so the pane now shows a row with an Allow button when Mail writes
  are on and the grant is missing.

### Changed

- **Mail's everyday reads no longer wait on Mail.** With Full Disk Access, `list_messages`,
  `count_messages`, `list_mailboxes` with counts, `get_message` and `list_attachments` answer from
  Mail's search index and the message files, and send Mail no Apple Event at all. On a
  210,000-message store, listing twenty messages took 8.4 s and now takes milliseconds;
  `list_mailboxes` took 1.2 s, `count_messages` 0.77 s and `get_message` 0.45 s, nearly all of it
  Apple Events for columns the index already holds. `list_messages` is no longer capped at 50 when
  the index answers, and its `source` says which lane did. `count_messages` reports `unread.index`
  alone when the index answers, and Mail's cached badge figure only when it cannot; counts from
  `list_mailboxes` now agree with it, Gmail labels included, and are null for a mailbox the index
  does not hold rather than zero. Without Full Disk Access, or for a mailbox the index has no row
  for, each still asks Mail.
- **A sender's display name is quoted the way Mail writes it.** Results built from the index,
  `search_messages` and `get_thread` included, gave `Doe, Jane <jane@example.com>`, which reads as
  two recipients. They now give `"Doe, Jane" <jane@example.com>`, matching Mail's own `sender` —
  which differed on 18 of 20 messages of an Exchange account.
- **The account list stops costing a second a minute.** It was cached for 60 s, so the first call
  after every pause waited about a second for Mail to list its accounts again. An expired list is
  now served at once and refreshed behind the call, and an account name it does not know is read
  afresh before it is refused.
- **A new message, reply or forward keeps your signature.** The text you give goes in above the
  signature Mail adds, as it always did, and the signature stays below it, an image in it
  included; the check that the text landed reads back your text followed by the signature.
  Changing a draft that already exists with `update_draft` and a `body` still replaces everything
  you wrote in it, signature included.
- **Editing a draft is faster and interrupts less.** The text is selected without moving the caret
  line by line and without a copy for every step, so Mail comes to the front once, to paste, and your
  clipboard and the app you were in are put back afterwards.
- **`apple_mail_list_open_drafts` returns a handle for each window.** It also reports From, To, Cc and
  Bcc, and the start of the quoted message, so a draft can be reviewed and then edited without
  searching for it first.
- **Reminders' `list_lists` takes seconds, not half a minute.** It sent five Apple Events per list
  and took 17–29 s for twelve lists. It now reads the list tree in bulk, and takes each list's
  counts from the Reminders store with Full Disk Access (1 ms, agreeing with Reminders on every
  list measured) or from one chained Apple Event without it. A list whose counts could not be read
  reports null rather than zero. `list_accounts` reports an account's `reminderCount` as null when
  Reminders will not count it, which it never does on macOS 27, instead of 0.

### Fixed

- **Two drafts with the same subject are no longer refused.** Two replies in one thread share a
  title, and the old edit gave up rather than guess which window was meant. Each window now has its
  own handle, so the right one is edited and the other is left as it was.
- **A missing Accessibility grant is explained once, in plain words.** Each draft tool said so in its
  own way, and some only said it could not read the window. They now say what the missing grant
  stopped and where to turn it on.
- **`apple_reminders_get_reminder` answers instead of timing out.** It read sixteen properties as
  separate Apple Events, each costing about a second while Reminders resolved the reminder again,
  and ran past the 30 s timeout on every call. It now reads them in one event of about a second, and
  names the reminder's list from the store when it can. A reminder Reminders no longer has is
  reported as not found rather than as a row of empty fields.

## [1.31.0] - 2026-10-25

**Simulator folds iPhone Duo.** Simulator can fold and unfold the Duo and drive either screen,
its taps stay on the simulator window, and desktop selects a list row without clicking it.

### Added

- **Desktop can select a list row without clicking it.** `apple_desktop_select` chooses a sidebar
  entry or a table or outline row, given the row or the label inside it that a search by name finds.
  It is what a click on the row does, without moving the pointer or bringing the app forward. Rows
  like these usually have no press action, so they were missing from the default tree and a click
  was the only way in; the tree now lists them, marked `selectable`, and `press` on one says to use
  `select`. Found driving Xcode's Device Hub, whose device list works this way. It is a `run` step.
- **Simulator can fold and unfold iPhone Duo.** `apple_simulator_set_pose` sets a foldable
  simulator closed, partially open or open through Device Hub's pose buttons, the only way there
  is, selecting the device first if no window shows it, and confirms which screen it then draws.
  An open Duo is readable and pressable like any other device; the window listings name the screen
  as `display`.

### Fixed

- **A simulator tap can no longer land outside the simulator.** `apple_simulator_tap` and `swipe`
  checked the point against the device screen, then clicked wherever the screen's reported frame put
  it on the Mac. Device Hub reports iPhone Duo's screen away from where it draws it, so on a Duo
  that was another app's window. Both now refuse when the screen is not on its window, and when the
  Mac point is not on the simulator's window, as desktop clicks already did. On the Duo, press works.
- **An unfolded iPhone Duo is found.** Only the device's main screen was matched, which on the Duo
  is the outer one, so an open Duo was "not found". Every built-in screen is matched now, and Device
  Hub keeps one for each panel once the Duo has been opened, so the one actually drawn is asked of
  `devicectl`.
- **Finding the device screen in Device Hub stops before the app's own tree**, which made the
  search run out of time on an iPhone Duo.

## [1.30.0] - 2026-10-22

**New mail no longer arrives quoted.** A new message is written the way a reply is, so people
reading it outside Mail stop seeing it as one long quotation, and a draft that is already open can
now take attachments.

### Fixed

- **A new mail no longer reaches its recipient as one long quote.** `apple_mail_send_message` set
  the body through AppleScript, and Mail wraps a body set that way in a quotation. Mail hides it,
  but Outlook and every other client show it, and the plain-text part had `> ` before every line.
  The step meant to remove it needed a permission Cupertino doesn't hold, so it failed every time,
  and the failure was dropped as cosmetic. A new message is now composed the way a reply is: the
  body and any files are pasted into the window and read back, and nothing is assigned, so there
  is no quote to remove. `apple_mail_update_draft` recreates a draft the same way. Without
  Cupertino, a body that stays quoted is reported as `quoted: true` and is never sent like that.

### Added

- **Mail attaches files to a draft that is already open.** `apple_mail_update_draft` takes
  `attachments`, and its `body` is now optional, so "attach the PDF to that reply" no longer means
  driving Mail's File menu by hand. The files are pasted into the draft's own composer window
  after your text and above any quoted original, the way a file copied in Finder pastes, and
  nothing is saved until each one shows up in the window with your text unchanged. Threading and
  the quote stay as they were. With no window open, files only go on when the body is rewritten
  too, on a draft that is not a reply.

## [1.29.1] - 2026-10-21

**Safari network capture, fixed.** A body is saved whole or refused, a request body reads whole
when its response was cut short, and a page that polls keeps every answer.

### Fixed

- **A saved body is whole, or nothing is saved.** If the page dropped a large body from its buffer
  while `apple_safari_network_get` was still pulling it, the part already pulled was saved as the
  file and reported as a success: a PDF missing its tail, which still opens. The pull now checks it
  got every character and refuses otherwise.
- **A request body reads whole when the response was cut short.** With `part: "request"`,
  `jsonPath`, `decode` and `saveAs` refused whenever the response had gone past `maxBodyBytes`, and
  sent you to record again for nothing. Request bodies are never cut, so they are now judged on
  their own.
- **A page that polls with one request keeps every answer.** A page that reopens the same request
  from its `onreadystatechange` handler had every answered poll but the last recorded as
  "Aborted", with no status or body.
- **A save never writes through a symlink.** Saving with `overwrite` (Mail, Notes and Messages
  attachments, Safari's `saveAs`) followed a symlink of the same name in the download folder, so
  the bytes could land outside it. It now refuses.

## [1.29.0] - 2026-10-21

**Safari shows what a page fetched.** Record a tab's requests and console errors, read any
response, and save a file a site hands over as base64 inside JSON straight to your Downloads.

### Added

- **Safari can show what a page fetched.** With the new "Read network traffic" setting on, three
  tools appear: `apple_safari_network_record` starts and stops recording on an open tab,
  `apple_safari_network_list` lists the requests it made, with method, address, status and timing,
  and `apple_safari_network_get` reads one request's headers and response. It answers the questions
  a page's text cannot, such as why a button did nothing or which call came back with an error. The
  setting is off by default, recording is per tab and ends on its own after 15 minutes unless you
  ask for longer, and it works only on websites you have allowed the Cupertino extension on.
- **A file inside a response can be saved straight to disk.** Some sites hand over a document, a
  signed PDF for instance, as base64 inside a JSON response rather than as a download.
  `apple_safari_network_get` can pick that field out, decode it and save it to your Downloads
  folder in one call, without the file passing through the conversation. Saving a file, and
  reloading a tab to record it from the start, also need the write setting.
- **What it cannot see, and what it does not hide.** Only the page's own `fetch` and
  `XMLHttpRequest` calls and its console errors are recorded: nothing from embedded frames, web or
  service workers, or WebSockets. Headers that carry credentials are masked, but response bodies
  and addresses are returned as the page received them, so a body or a link holding a token comes
  back with the token in it.

## [1.28.1] - 2026-10-17

**Replies work with Mail in the menu bar.** A reply or forward no longer stops to send you to
Accessibility settings when Mail simply has no window open.

### Fixed

- **A reply no longer blames Accessibility when Mail just has no window open.** With Mail closed
  down to the menu bar, `apple_desktop_list_windows` refused instead of listing none, and Mail's
  reply and forward read that refusal as a missing grant: nothing was written, and you were sent
  to toggle a permission that was already on. Listing an app with no windows now answers an empty
  list, so the reply goes ahead.

## [1.28.0] - 2026-10-13

**Mail attaches files.** Sending, replying and forwarding take local files, which a draft shows you
before anything goes out, and Contacts now recognises one person held in two accounts.

### Added

- **Mail can attach files.** `apple_mail_send_message`, `reply_to_message` and `forward_message`
  take `attachments`, absolute paths to local files, which Mail places after the text the way a
  file dragged into a composer is placed. On a draft, the default, you see the files before
  anything is sent. Attaching and sending in the same call is refused unless
  `APPLE_MAIL_ALLOW_FILE_SEND` is set, because nobody reviews it and a path can name any file the
  server can read. A file Mail refuses stops the call before anything is sent, and the composer
  it opened is closed again.

### Fixed

- **Contacts recognises one person held in two accounts.** Someone in both iCloud and Google came
  back from `apple_contacts_resolve_handles` as ambiguous, with no name, because the link id that
  joins their two cards was read as a number and the column holds text.
- **Contacts names the right ref when a person has gone.** Updating a contact deleted in the
  meantime said `No contact for ref "No contact with id …"`, quoting Contacts' own message where
  the ref you passed belonged.
- **Desktop, Screen, Sound and Simulator no longer grow over a long session.** The app serves
  them itself, and each request left Foundation's temporary objects behind until the client
  disconnected. They are now released after every request.

## [1.27.0] - 2026-10-13

**Right-click and drag on the desktop.** Desktop opens context menus and drags between two points,
and switching a surface on or off now reaches every client already wired to Cupertino.

### Added

- **Desktop can right-click and drag.** `apple_desktop_show_menu` opens an element's context menu
  without moving the pointer or bringing the app forward, and the tree marks which elements offer
  one. For a view with nothing to ask, such as a drawing canvas, `apple_desktop_click` now takes
  `button: "right"`. While a menu is open, `ui_tree` and `find_elements` list its items first,
  wherever the app hung it, so an item is pressed like any other control. `apple_desktop_drag`
  presses, moves and releases between two handles or points, for moving something on a canvas, a
  slider or a splitter; the press and the drop are both refused unless they land on a window of an
  app within reach. Both are `run` steps.

### Changed

- **Clients you have configured stay current.** Switching a surface on adds it to every client
  already wired to Cupertino, and switching one off takes it out, without a visit to each client's
  pane. A surface that arrives in an update and starts switched on is added at the next launch, and
  an entry still pointing at a copy of Cupertino that is no longer there is pointed at this one. A
  client that has never been configured is left alone, and so is one wired to another copy of
  Cupertino that is still installed. Entries that are already right are not rewritten. A folder's
  `.mcp.json` is never touched. It is off in a copy that is not in an Applications folder, and
  `defaults write io.mgcrea.cupertino autoWireClients -bool NO` turns it off altogether.

### Fixed

- **A Desktop click right after bringing an app forward is no longer refused.** `click` and `hover`
  at a point, given the app's `bundleId`, could answer that the point was "not on a window of" an
  app whose window covered it. The app had come to the front, but its window had not yet been
  stacked on top. The check now waits up to half a second for the window to arrive.

- **Updating a Mail draft no longer deletes it when the save fails.** `apple_mail_update_draft`
  took any other draft already carrying the subject, such as one of Mail's autosaved copies, as
  proof that the replacement was saved, and deleted the original with nothing saved in its place.

- **An element reporting an impossible frame no longer quits Cupertino.** A window or control whose
  frame came back as NaN, as some Simulator windows' do, made `ui_tree`, `find_elements` or
  `list_windows` terminate the app and every surface's connection with it. It now reads as an
  element with no frame.

- **Mail's account allowlist holds for mailboxes.** With `APPLE_MAIL_ACCOUNTS` naming no account
  that exists, `apple_mail_list_mailboxes` listed every account's mailboxes instead of none.

- **`apple_desktop_key` refuses modifiers it cannot read.** A `modifiers` given as a string, or a
  list with something other than names in it, was dropped and the bare key sent, so "a" was typed
  where select-all was meant and the call still reported success.

- **The activity log no longer reports a removed record after a full disk.** A write that failed
  could leave an empty log file behind, and the next launch started a new chain from it, so
  verification said a record was missing from a log nothing had been removed from.

- **Safari says when it may need reopening.** A page action that times out while no site has been
  captured for over half an hour now names a stopped extension as the likely cause, rather than
  only a missing site permission.

## [1.26.0] - 2026-10-06

**Review your open Mail draft, and drive the menu bar.** Mail reads the compose windows you have
open, Desktop reads and presses menu bar items without taking the focus, and a driving session can
be stopped from its card.

### Added

- **`apple_mail_list_open_drafts` reads the drafts you have open in Mail.** Every compose window,
  with its subject, From, the recipients as Mail shows them, your own text kept apart from the
  message it quotes, and the opening of that quote. "Review my draft" now works without naming a
  message, including a draft Mail has not yet saved anywhere a search could find. Each one carries
  the refs Mail autosaved it under, for the recipients' addresses and for `apple_mail_update_draft`.
  It only reads: nothing is focused or brought to the front.

- **Desktop reads and presses menu bar items by title.** `apple_desktop_menu` reads one menu by its
  title path, `[]` being the bar itself, with each item's enabled state, checkmark, shortcut and
  submenu. `apple_desktop_press_menu` presses an item by path. Both work with the app in the
  background, so choosing View ▸ Show Sidebar no longer means clicking at screen points and taking
  the focus from you.

- **The driving card has a cross that stops the session**, as Stop driving in the menu bar does. A
  stop is a no, not only an end: the next action is refused for 30 seconds, saying you stopped it,
  as a cancelled countdown already was. An agent cannot press the cross itself.

- **A driving session keeps the display awake.** Accessibility presses are not input, so the idle
  timer ran on, and a Mac that locks on display sleep left the agent driving the lock screen.

### Fixed

- **Searching mail by subject finds replies.** `apple_mail_search_messages` matched `subject` and
  `query` against the subject without its "Re: " or "Fwd: ", so searching for a reply by the subject
  Mail displays found nothing.

- **Quitting Cupertino stops every server it started.** Servers were left to notice their input
  closing, and one that was wedged outlived the app, still holding its permissions. Quitting and the
  relaunch after an update now ask each one to stop, and force any still running three seconds
  later. The relaunch also stops accepting connections first, so a client connecting mid-update no
  longer starts a server from the outgoing version.

- **Check for Updates no longer stays on "Checking…"** when a check ends with nothing to show.

- **Wiring a client whose config file is a symlink works.** The write lands on the file the link
  points to, the link stays a link, and the backup is a real copy. A config caught empty while
  another program rewrites it is read once more before it is treated as empty.

- **A licence key a mail client wrapped across lines is accepted.** The line breaks made a genuine
  key read as malformed.

- **Screen capture's description follows the "Capture any application" setting.** With it on, the
  tool still said it could never capture an arbitrary app, so an agent fell back to `screencapture`
  and brought the app forward for every look, taking the focus from you each time.

### Internal

- Every licence minted in Stripe test mode is now on the shipped revocation list, not only the
  ones already marked revoked.
- The licence API fulfils a delayed payment when it settles and a checkout a 100%-off code made
  free, revokes a licence refunded before it existed, leaves one alone on a dispute inquiry, handles
  each Stripe event once, and refuses a `CURRENT_MAJOR` the app cannot read.
- The website has a changelog with a page and a social card per release, and a twenty-second tour
  of the app under the hero.
- CI refuses a pre-release app tag and reads the signing secrets from the `release` environment on
  tags only, dropping them once signing is done; `mcp-publisher` and the Node runtime tarball are
  checked against pinned digests, and `make sign` fails when any signature does. `make install`
  can replace the Debug copy it installed.

## [1.25.0] - 2026-10-03

**Desktop driving can no longer type into the wrong app.** Keystrokes and clicks are checked against
the apps you allowed, removing a Maps place asks for confirmation, Safari clicks land in the tab they
were meant for, and the audit log survives a full disk.

### Changed

- **Removing a place from Maps takes an explicit `confirm`.** `apple_maps_remove_favorite` and
  `apple_maps_remove_saved_place` both delete on every device signed in to the account, through
  iCloud, and now refuse a call without `confirm: true` — before Maps is opened, in the second
  case. Every other destructive tool on every surface already asked.

- **Safari element ids name the page load they came from.** An id now reads `3f9a2c1d-e12` rather
  than `e12`, and a click or fill goes only to the tab that handed it out. With two tabs on the same
  URL, `click e12` from one tab's list could be claimed by the other and press its `e12` instead,
  with nothing in the answer saying which tab had acted. An id whose page has since reloaded or
  closed is refused rather than guessed at; list the elements again. Tabs open across the update
  need a reload first.

- **Every surface's diagnostics report the same things in the same places.** `server` is which
  build is running, with its version and commit, and `settings` is how it is configured — the write
  gate, prompts, on-demand tools and the result cap. Notes, Reminders and Calendar used to file their
  lane report under `server` and so could not report their own version; their lanes now sit beside
  it, as everyone else's do. Contacts' diagnostics stopped saying its dictionary offers a delete.

### Fixed

- **Desktop driving no longer types into whatever happens to be in front.** A `type`, `key`,
  `click` or `hover` that named no application went to the frontmost one, even when the surface's
  reach did not include it — so with Terminal in front, text meant for another app went into a
  shell. The frontmost application is now checked against the surface's reach before anything is
  posted, and checked again after the on-screen countdown, since that is when the person at the
  keyboard may switch apps. A click or hover is also refused unless the point is actually on one of
  that application's windows, and no surface can drive Cupertino itself, whatever its reach.

- **A recording ends when the client that started it goes.** A microphone recording outlived its
  client and its editor, with the indicator up and nobody left holding a `stop_recording`; switching
  Sound or recording off did not end one already running either. Both now finalise it. Recordings
  are written readable by you alone, as screen captures are.

- **Screen capture honours a surface being switched off.** A surface switched off in Settings could
  still have its window photographed, by name or, with "Capture any application", by bundle id.
  Both are refused now, before anything is captured.

- **The Activity window and the audit log see Desktop, Simulator, Screen and Sound.** Calls to the
  surfaces Cupertino serves itself were missing from both, and their sessions read zero calls
  however hard they were driven. A trial running out also closes those sessions now, as it already
  closed every other surface's.

- **The audit log survives a disk that will not take a write.** A failed append used to advance the
  chain in memory anyway, so the next record that landed linked to one that never had, and
  verification reported a full disk as tampering. The log now continues from what is actually on
  disk and files a notice saying how many records were not written. A Keychain prompt dismissed while
  signing an export also no longer replaces the signing key recipients have pinned.

- **Installing an update with a Screen or Sound session open no longer kills the app mid-install.**
  The updater stopped every session's process, and those two report Cupertino's own.

- **A second copy of Cupertino quitting no longer takes the running one's socket with it**, and the
  watch that notices the socket being replaced now actually runs.

- **`apple_mail_save_attachment` writes the attachment, not three bytes of whitespace.** When Mail
  keeps an attachment beside the message rather than inside it, the blank part left in its place
  was taken for the file. And `apple_mail_get_message` stopped saying an attachment could not be fetched when
  `save_attachment` could fetch it; the note now names only the files Mail has not downloaded.

- **Moving a reminder keeps its due time.** A reminder due at 16:40 arrived in the other list as
  due that day, all day.

- **A server's own log output stays inside Cupertino.** Whatever a server wrote to stderr was also
  copied to the app's standard error, outside the redaction calls get, and into a file that
  outlives the process. It now stays in the in-app log only.

- `APPLE_*_DEBUG=0` turned debug logging on, like any other non-empty value; it now means off.
  Searching Messages no longer holds every recent message in memory at once to decode it; it reads
  one at a time and stops once it has a page.

### Internal

- The licence API rate-limits its public routes per address, stops showing a key a week after it
  was issued, refuses a checkout with no payment status rather than reading it as paid, and caps
  the webhook body before reading it.
- The revocation list is checked in a job that can read the Cloudflare token. As a step in the test
  job it read an empty token on every run and skipped green; an app tag now fails without it.
- CI actions are pinned to commits, every embedded Node tarball is checked against nodejs.org's
  published checksums, and the bundled runtime moves to Node 24.20.0. `release-app` runs in a
  `release` environment so the signing and update keys can be scoped away from pull requests.
- New gates: `make audit-log-check`, `make host-check` (the socket, handshake and teardown, against
  a socket under /tmp) and `make bridge-protocol-check`. `llms.txt` is checked against the shipped
  surfaces, which caught it still naming 1.23.0. The linter can now fail the build.
- One confined-write helper and one build config for every package, stricter TypeScript settings,
  and a security policy rewritten for the surfaces that actually ship.

## [1.24.1] - 2026-09-29

### Fixed

- **`apple_safari_read_page` reads the tab as it is now, not as it looked while loading.** A
  single-page app that renders its frame and then fetches its content was stored as the empty
  frame: Shopify's app-listing form came back as "Skip to content" for as long as the tab was open,
  while `page_elements` could see every field on it. The read now asks the open tab first and says
  `source: "live"`; a tab that cannot answer within a couple of seconds — in the background, or
  closed — still gets the stored capture, marked `source: "capture"` with a `liveRead` line saying
  why. The stored capture itself also stopped giving up at the first quiet moment, so it now
  catches a page that renders after a fetch. The new wait is `APPLE_SAFARI_LIVE_READ_TIMEOUT_MS`.
  Tabs open across the update need a reload before they answer live.

- **`apple_safari_page_elements` can read a form.** Checkboxes and radios now say whether they are
  ticked, radios are reported as radios rather than checkboxes, a select reports the option it
  shows, and a greyed-out control is listed with `disabled: true` instead of being left out. A
  field value cut at the 200-character default now says so, with its full length, and
  `maxValueChars` raises the cap. A select asking for a card's expiry is withheld like any other
  card field.

- **`apple_safari_fill` works on React forms.** It used to put the text in the box without React
  noticing, so the form kept its old value and a Save sent that instead; Shopify's app-listing form
  was the case that showed it. It now writes the value the way a keystroke does. It can also choose
  an option in a select, by the text the option shows, and it refuses a checkbox or radio with a
  pointer to `apple_safari_click` rather than doing something a caller cannot predict.

## [1.24.0] - 2026-09-26

### Added

- **The Simulator surface works on Xcode 27, through DeviceHub.** Xcode 27 ships no Simulator.app;
  the simulator's window belongs to DeviceHub, which bridges the device's accessibility tree the
  same way. The surface now drives whichever of the two is showing the simulator, finds the device
  screen DeviceHub nests beside its sidebar and inspector, and still reaches those two applications
  and nothing else. Every tool was measured working against an iPhone 18 Pro on iOS 27.0, including
  rotation, which DeviceHub's menus no longer list but whose shortcuts it keeps.

  Two Xcode 27 changes had to be worked around, and both fail without a sign. AppKit reports
  DeviceHub's process id as -1, so every Accessibility call went to no process and answered like an
  app with no accessibility at all; the driver now finds the process by its executable. And device
  types no longer carry their screen size in `profile.plist`, so the point size is read from
  `capabilities.plist`, where Xcode 27 moved it. An earlier entry claimed the surface was working on
  Xcode 27; only its icon was. A physical device shown in DeviceHub remains out of reach: its screen
  is a video with no tree behind it.

- **The on-screen notice can be placed, resized and given a sound.** Three settings in Settings →
  General: which of six places along the top or bottom edge of the display the card sits in, how
  large it is drawn, and whether it plays a sound arriving and leaving. The top-right corner it
  shipped in is not free for everyone — it is where menu bar apps drop their panels, where Xcode
  parks its inspector, and on a laptop with a notch it is the narrowest part of the visible frame.

  Six places rather than eight, because the vertical middle is where the person is looking and is
  the one place a notice must not cover. The position control draws them inside the outline of a
  display rather than listing them in a menu, since the answer is a geometry rather than a phrase,
  and a Preview button puts a sample card where the real one would go — the setting is otherwise
  unanswerable from the window it is set in, because the card only appears while an agent is
  working.

  The size is a scale applied to every length in the card, the panel and padding as well as both
  type sizes, rather than a transform on the rendered layer — which looks identical in a screenshot
  and wrong on the screen, because it would blow up a bitmap of the text. Medium is scale 1 exactly,
  so a Mac that never opens the setting sees no change.

  The sound is a choice of the Mac's own alert sounds, one for the card arriving and one for it
  going, with a volume slider. They ship with every Mac, so there is nothing to bundle, and the menu
  is read from `/System/Library/Sounds` rather than written out — it is whatever this macOS has.
  There is no separate switch: "None" is a row in each menu, because a switch beside two menus has a
  fourth state that says nothing the menus do not already say. Picking a sound plays it, since a
  sound is chosen by ear, and the volume plays a sample when the slider is let go rather than on
  every step. It starts silent, at a third of full if chosen, where an alert sound reads as a cue
  under what you are doing rather than as an alert.

  All of it is appearance and none of it can stop the card appearing, change what it says, or move
  it off the display holding the application being driven. This is the only warning the person at
  the keyboard gets, and `docs/desktop.md` records what happened without one. Sounds are silent
  under a screenshot run whatever is chosen, and fire when the card arrives and when it goes rather
  than on each step — an agent working through a sequence shows one card, so it is twice a session
  and not twice a keystroke.

  The placement arithmetic lives in `NoticeStyle` with no dependency beyond `CGRect` and `make unit`
  pins it, because it is silent when wrong: AppKit's y grows upward, and a sign error puts the card
  under the Dock, where it looks exactly like a card that never appeared. So is the volume, which is
  the other value that can be wrong invisibly — `NSArgumentDomain` hands back strings, so a volume
  of 0 read as a `Double` is nil and falls through to a default that is a third of full, which is
  the opposite of what was asked for.

## [1.23.0] - 2026-09-18

### Changed

- **`apple_mail_update_draft` now edits a reply draft instead of refusing it.** Revising a draft is
  the most common thing asked of this server — "draft a reply, now change this line" — and it was
  the one thing the tool would not do. Rewriting a draft meant RECREATING it, which cannot carry
  `In-Reply-To` across, so a reply draft was refused outright and the only way through was deleting
  it in Mail by hand.

  Recreating was never the only option; it was the only one reachable from Apple Events. The draft's
  own composer window is still on screen — nothing in this server closes one — and a body replaced
  in that window saves back to the same draft, so threading, attachments and the quoted original all
  survive because nothing is remade. `update_draft` now does that first and falls back to recreating
  only when no composer is open. The result says which route it took in `method`, and a ref stays
  valid across an in-place edit.

  Telling the draft's own text from the message it quotes is the whole difficulty, and
  `AXBlockQuoteLevel` answers it exactly: the sender's paragraphs read 0, and the attribution line
  and everything below it read 1 — for a forward as well as a reply, which was measured rather than
  assumed. The selection is then proved before anything is replaced: it is copied back and must
  equal the composer's own text exactly, because `AXSelectedText` reads null on Mail's composer and
  the pasteboard is the only place a selection is legible. Selecting and copying change nothing, so
  a selection that cannot be made to match costs a refusal rather than somebody's draft. Measured on
  macOS 27.0 (build 26A428) and verified end to end against a live Mail on a forward draft — the
  kind recreation refuses — which came back with one draft, its `References` header intact and the
  forwarded message still under the new text. `docs/mail-compose.md` carries the sequence and the
  readings, and `node scripts/verify-mail-ax.mjs --compose` re-runs the whole thing.

### Fixed

- **Opening or resizing a window could abort the app.** Diagnosed from a crash report: naming a
  window for AppKit's frame autosave makes it write the frame out from inside `-[NSWindow
_setFrameCommon:]` — so a resize SwiftUI itself performs during the window's own layout pass
  persists a frame, persisting posts `NSUserDefaultsDidChange`, an `@AppStorage` observer reads that
  as a settings change and dirties the hosting view, and the `setNeedsUpdateConstraints` that
  follows lands inside the layout pass that is still running. AppKit throws rather than re-enter,
  nobody catches it, and the process takes SIGABRT. It needs no bad frame and no bad window: one
  `@AppStorage` anywhere in the app is fuel enough. The frame is still remembered, but it is read
  with `setFrameUsingName` and written a turn later by a saver that only believes a person's own
  resize or move — never a size SwiftUI tried on its own. The key and its format are unchanged, so a
  frame saved by an earlier build still restores.

- **Every accent, em dash and curly quote in a composed mail was corrupted.** `pbcopy` and
  `pbpaste` encode in the LOCALE's character set, and this server is spawned by the app with an
  environment naming none — so they fell back to MacRoman, and every byte outside ASCII was wrong
  in both directions. A body pasted into a composer arrived with `—` turned into `‚Äî`. Not a
  display artefact: that is what went into the draft, and what would have gone into the mail. The
  read is worse in kind, because the clipboard is BORROWED — read, overwritten, put back — so
  replying to a mail handed back a corrupted copy of whatever the person had copied. Both verbs
  now name `LC_CTYPE=UTF-8`, which sets the encoding and nothing else. Found by a live rewrite
  whose read-back would not match, and verified end to end: `é à ç œ « »` and `—` now reach the
  stored draft intact.

- **A mailbox holding fewer messages than the limit could not be listed at all.**
  `apple_mail_list_messages` came back with a null subject, null sender and an unusable `#null`
  ref on every row — so nothing else could act on any of them. `slice(from, to)` on an Apple
  Events specifier is INCLUSIVE of `to`, not exclusive like JavaScript's, so asking for `n`
  messages asked for `n + 1`; when `n` was the whole mailbox that ran one past the end, raised
  `Invalid index.`, and left every batched property read empty. Drafts is where it was found,
  because a Drafts mailbox almost always holds fewer messages than the limit — an agent that had
  just written a reply could not find the draft again to revise it. The same off-by-one was in
  `SENT_SINCE`, where it matters most: that is the read deciding whether a reply was SENT, and on
  a Sent mailbox smaller than the limit it answered "it does NOT appear to have been sent" for a
  mail that had gone, inviting a second send. Measured against a live Mail: `slice(0, 303)` on a
  303-message mailbox raises, `slice(0, 302)` returns all 303.

  The stubs had hidden it by being kinder than Mail — they modelled
  `Array.prototype.slice`, which is exclusive and forgiving of an index past the end. They now
  raise where Mail raises, and 7 of the 9 existing `sent-since` tests fail without the fix.

- **`apple_mail_reply_to_message` and `apple_mail_forward_message` reported a correct draft as a
  failure.** The composer was read back once, immediately after the paste — but `apple_desktop_key`
  returns when the keystroke is POSTED, and WebKit has still to take it, edit the document and
  republish an accessibility tree. On a long message the read lost that race and the reply came back
  `bodyVerified: false` with "SOMETHING DID land in it that could not be read back", for a body that
  was in fact perfect. Worse, that message tells its reader not to retry. Measured against a reply
  quoting a 322-element newsletter. The read-back is now polled, the same way the focus poll above
  it already was.

## [1.22.1] - 2026-09-16

### Fixed

- **Full Disk Access read as denied on every Mac running macOS 27, whether it was granted or not.**
  Cupertino tells whether the grant is in place by asking whether one file that only Full Disk
  Access can open is readable, and on macOS 27 that file no longer exists. A missing file answered
  "no" either way, so the row said denied while every server's own diagnostics, reading their own
  stores, said granted — and it sent people off to grant a permission they already had.

  A file that is not there proves nothing about permission. When it is gone, Cupertino now asks
  the same question of the first Mail, Messages, Safari, Notes or Calendar store on the Mac, each of
  which has been measured as unreadable without the grant.

## [1.22.0] - 2026-09-16

### Added

- **`apple_desktop_set_window_frame`, so the `rect` the surface reports can also be written.**
  `apple_desktop_list_windows` has always returned a window's position and size and nothing could
  set them, which left one ordinary thing — narrowing a window until its toolbar overflows — with no
  route through this surface at all. The alternative was `osascript` and System Events, and that is
  the one route this surface must not take: Accessibility attaches to the process RESPONSIBLE for
  `osascript`, so it would have meant granting a terminal the right to drive every application on
  the Mac. The write belongs in the app that already holds the grant. It needs no new permission and
  sits behind the writes and reach switches that were already there.

  Every component is optional, so `width` alone narrows a window without deciding where it goes, and
  the numbers are the same screen points, top-left origin, that every other answer here uses.

  **It reports what the window did, not what was asked.** AppKit enforces a window's own minimum
  size silently: a window with a 900-point floor asked for 600 lands at 900 with no error anywhere
  along the way. The answer carries `requested`, `actual` and `confirmed` so a caller can see the
  clamp instead of going on to measure a window it never got.

- **Agents now warn you before they take the keyboard and mouse.** Until now the orange card
  appeared in the same instant as the first click or keystroke, so somebody halfway through a
  sentence had no chance to stop. When you have used the Mac in the last 20 seconds, the first
  driving call of a Desktop or Simulator sequence now puts a card up first: "Cupertino will drive
  Safari in 3 s", with a Cancel button. Leave it and the agent goes ahead; cancel and nothing is
  posted, the agent is told you said no, and it cannot put the card back in front of you for 30
  seconds. A Mac nobody has touched for 20 seconds is driven straight away, as before.

  The Access card for Desktop and Simulator has a "Before driving" setting: count down, ask first
  (Allow or Don't, where no answer within 25 seconds is a no), or nothing, which is the old
  behaviour. The countdown length and how long an idle session lasts are set there too.

- **Driving is now a session that ends, and ending it gives you your app back.** The card used to
  vanish four seconds after each action, even while the agent was still thinking about the next
  one, and the driven app stayed in front afterwards, so there was no telling a pause from the
  end. The card now stays up for as long as the agent holds the screen. The session ends when the
  agent calls the new `apple_desktop_release` or `apple_simulator_release`, when you press Stop
  driving in the menu bar, when no call arrives for 45 seconds, or a few seconds after the client
  disconnects. When it ends, the app you were using comes back to the front, unless you had
  already switched to something yourself. A green card says the keyboard and mouse are yours
  again.

- **`apple_desktop_run` takes a whole interaction in one call.** Steps are the desktop verbs
  (press, type, key, click, hover, focus and the rest), a few reads, and `wait`. Every step is
  checked before the first one runs, so a mistake in step five cannot leave a form half filled.
  The run stops at the first step that fails and says which one, and `releaseAfter` hands the Mac
  back when every step completed.

- **Settings has an About pane and a Help pane.** Which build this is — the version, the system,
  the model — used to be answered in the first section of General, the page about launching at
  login. It is a pane of its own now, with the app icon, the bundle id and the signing identity
  beside it, and the version line in the menu bar is a button that opens it rather than text that
  does nothing. Help is new as well: the same three links the Help menu carries, reachable when no
  window is open, which is when somebody is most likely to want them.

### Changed

- **`apple_desktop_hover` no longer refuses while somebody is using the Mac.** It used to fail
  whenever there had been input in the last two seconds, and that refusal put no card on screen,
  which is why hovering looked like it never announced itself. It now waits for the same warning
  every other driving call gets.

- **The Settings sidebar is grouped into what Cupertino does, then what it did.** General, Activity
  and Permissions are the panes you configure; What's New, Updates, About and Help are the ones you
  open when you want to know what this build is or something has gone wrong; License is last. No
  stored selection moves, so the first-run licence prompt still lands where it did.

- **The menu bar panel matches the fleet's other apps.** The version sits at the trailing edge of
  the footer, as a button to the new About pane rather than as a suffix to the app's name, and the
  row finally carries ⌘O and ⌘Q. Tooltips lose their trailing clauses: "Logs (⌘L) — what every
  client has called, live" is now "Logs (⌘L)", built from the action's own name and shortcut so the
  two cannot disagree.

### Fixed

- **Every desktop call against Finder found no windows.** Finder answers `kAXWindows` with an empty
  list while a perfectly ordinary window is open on screen, and the same window is reachable only
  through `kAXChildren`. The window list is now the union of both, deduped, so Finder is drivable
  like anything else.

- **A call could wait forever.** Killing a server does not guarantee the end of its output: a
  grandchild that inherited the pipe holds it open after the child is gone, and the read behind it
  waited indefinitely no matter what the watchdog did. Those reads now give up once the deadline
  has passed and the child has exited, whoever still holds the pipe, and the watchdog escalates to
  SIGKILL for a server that outlives its grace period. Sound's `say` and the bridge's `open`, which
  had no timeout at all, are bounded the same way.

- **The Simulator row said Simulator was not installed, on a Mac running one.** Xcode 27 ships no
  `Simulator.app` — the simulator's window belongs to DeviceHub now — while LaunchServices goes on
  pointing at the path Xcode 26 used. The row fell back to the not-installed glyph with devices
  booted and the surface working. It now falls back to the app that owns that window today, and a
  Mac with no Xcode at all still says nothing is installed, which is still true.

- **The app offered a licence while the store was closed.** The website already gated its buy copy
  on whether the payment link resolves; the app's two buy buttons did not, so a build made while
  the store is shut still invited people to a page that could not sell them anything.

### Internal

- A persisted `ScreenshotMode` preference put a shipped build into screenshot mode on every launch,
  which also answered the licence question and trapped on launch once the stage key went with it.
  Screenshot flags are read from the argument domain alone now, and the licence branch they reached
  is fenced out of Release builds rather than merely documented as unreachable.
- `make appcast` verifies the signature it just made against the key compiled into the built app,
  refuses an empty one, treats `xmllint` as fatal, and removes the Ed25519 private key on every
  exit path instead of only the happy one. A silently unsigned feed is refused by every installed
  updater, with the fix reaching them only as the update they refuse.
- `### Internal` sections are dropped from the appcast as well as from the What's New pane; they
  were rendered into the dialog people read before installing an update.
- The Swift formatting guard asserts `swift --version` against a list of accepted toolchains, since
  Xcode 27's swift-format reports its own version as the literal string `main`.
- `push-worker-secrets` refuses any file but `.prod.vars` without an explicit `--env`, and no
  longer reads a test-mode secret set as live.
- CI's workflow token defaults to read-only, and the website's feedback slug is validated against
  the installed contract as a gate rather than a script nobody ran. Every page sends
  Cross-Origin-Opener-Policy, the 404 page is `noindex` instead of canonical, and Armada is
  cross-linked beside Bastion.
- The licence API claims a send in D1 before attempting it, answers 200 to what no retry can fix
  and 500 to what one can, and records why a licence was revoked, so a won dispute cannot restore a
  key that a refund revoked.
- Cross-actor globals are `nonisolated` by declaration rather than by assumption,
  `LicenseStore.demoLicensed` is an `Atomic<Bool>`, and the last identifiers spelled `Licence` are
  spelled `License`.

## [1.21.1] - 2026-09-11

### Fixed

- **A reply that went in fine came back as "SOMETHING DID land in it that could not be read back",
  and the same mix-up could have sent the wrong draft.** `apple_mail_reply_to_message` finds the
  composer it opened by its title, and a composer from an earlier attempt was still open under the
  same subject. Nothing in the native path closes one, so that is routine. Mail keeps composers as
  tabs, and the leftover was readable before the new one, so the title matched it first. ⌘V went to
  the composer Mail had in front, the read-back went to the leftover, and a correct reply was
  reported as a failure that a retry would paste twice. With `sendNow`, the send shortcut would
  have named the leftover as well.

  The call now checks the window list it takes before opening anything. If a composer with the
  reply's subject was already there, nothing is pasted, pressed or sent, and the note says to close
  the extra window and deal with the older one first. Handles are minted per call, so there is
  nothing to tell the two composers apart by, and guessing here means guessing which message to
  send.

- **Driven sequences blamed "someone using this Mac" for Cupertino's own keystrokes.** The idle
  reading behind `apple_desktop_user_activity` counts synthetic events, deliberately, so a sequence
  that posted a key always found input a moment ago. A native Mail reply reported "Someone used
  this Mac 0.2s ago" for its own ⌘V and sent the reader looking for a person who was not there.
  The tool now also returns `secondsSinceOwnInput`, the time since Cupertino last posted input, and
  Mail and Maps only name interference when the input came after that. A host too old to report it
  keeps the old comparison.

## [1.21.0] - 2026-09-10

### Added

- **`apple_desktop_click`, `apple_desktop_type` and `apple_desktop_key` can name the application they
  are meant for.** An agent that opened an application and clicked into it, while the person at the
  keyboard had switched to their editor, clicked into the editor — and the driving notice said so,
  "Cupertino is driving com.microsoft.VSCode", because it was true. These three verbs post into the
  session and took no target, so the event went to whatever was in front.

  `click` now takes `bundleId`, and `type` and `key` take `bundleId` or the `handle` of the field that
  was focused. The application is brought to the front and waited for; if it does not come, nothing
  is posted and the call says so, and the notice names the application meant. Leaving it out keeps
  the old behaviour. `hover` already worked this way and now shares the same refusal.

  Mail and Maps pass one. Mail's paste and its send and save shortcuts name the composer they are
  meant for, so Mail is brought forward or nothing is pressed, rather than ⌘V landing in whatever
  window someone switched to. Maps names itself when it closes its menu with Escape: its card opens
  behind whatever is in front, so a bare Escape went to that other application instead.

  One scope hole closed along the way: bringing an application forward skipped the reach check when
  that application was already in front, so `hover` could drive an application outside "Reach any
  application" as long as it happened to be frontmost.

- **Mail, Safari, Notes and the other Node surfaces now say when they change the screen.** The
  notice naming what Cupertino is driving was lit only by the in-process surfaces, because that is
  where synthetic input is posted. Everything else reaches its app by Apple Event, System Events or
  the Safari extension, so a Safari tab switching under someone, or Notes starting up because a note
  was written, came with no word from Cupertino at all.

  The app now decides from each call's tool name, before the server has acted on it, and the notice
  comes in tiers. Mail's compose tools raise Mail and press keys, so they get the orange card that
  asks for hands off the keyboard and mouse. Safari's page verbs and adding a Maps favourite change
  what is on screen without touching either, and get a quieter blue card that says you can keep
  working. A write to Notes, Reminders, Calendar, Contacts or Messages gets one only when it had to
  start the app, since that is all a person sees. A call that outlasts the notice's usual linger
  holds it until the reply arrives.

### Fixed

- **A reply that was sent came back as a reply that failed, and the note argued against the wrong
  retry.** `apple_mail_reply_to_message` composed a reply correctly and it went out — and then
  reported `ok: false`, `bodyVerified: false`, "the body did not go in", and "SOMETHING DID land in
  it that could not be read back, a retry would paste the reply in twice". Every part of that was
  false. What actually happened is that the person at the keyboard pressed Send while the call was
  still running.

  A composer that closes takes its Accessibility handle with it, so every read after that is a
  refusal — and `bodySize()` answered `-1` for a refusal while the caller compared it as an element
  count. `-1` against a real count reads as "the body changed", which is the signature of a paste
  that landed and cannot be matched. The same sentinel had a second edge in the System Events
  fallback: `-1` against `-1` reads as "nothing landed", which is the one branch that DISCARDS the
  composer, so an unreadable body could be thrown away rather than left on screen.

  Blind and different are now different answers. Before blaming the body, both compose paths ask
  whether the composer window is still there at all — nothing in them ever closes one, so a missing
  composer was taken by whoever is using the Mac. The native path then asks Mail whether the message
  reached Sent and says so with the timestamp, because sending and discarding leave the same empty
  screen and guessing wrong in either direction is expensive: a sent reply called a failure invites
  a retry that sends it twice. The Sent lookup deliberately does not use the envelope index, which
  is rebuilt on a schedule and was 47 minutes stale when this was found.

  Two smaller holes closed along the way. A composer that vanished before the paste's second attempt
  escaped as a bare channel error with no note at all; it now returns a described failure. And the
  send shortcut was posted without re-raising the composer, so a person who changed the foreground
  between the verifying read and the send took ⌘⇧D into their own window — it is raised again first,
  and if it cannot be raised nothing is pressed.

- **Listing Safari's tabs opened Safari.** `apple_safari_list_tabs` asked Safari for its windows by
  Apple Event, and an Apple Event launches an application that is not running, so a question about
  open tabs could put a browser on someone's screen. It now asks whether Safari is running first,
  which launches nothing. When it is not, the tool says so in words, with `running: false`, rather
  than returning an empty list that reads as a Safari with every window closed or as a missing
  permission.

## [1.20.1] - 2026-09-09

### Fixed

- **Cupertino crashed while driving the keyboard, taking every connected client down with it.**
  Four crash reports carry one signature: an `EXC_BREAKPOINT` inside HIToolbox on a
  `cupertino.session` thread, under `AccessibilityDriver.layoutKeyCodes()`. Measured on 1.18.0
  twice, on 1.19.1, and on 1.20.0 — it has been shipping since key codes first started resolving
  against the real keyboard layout rather than a fixed table.

  The lookup asked Text Input Services which layout was current on whatever thread the RPC arrived
  on, and HIToolbox enumerates the input source list under a `dispatch_assert_queue`. An off-main
  call trips a runtime trap and the process dies, so a single `apple_desktop_key` took down every
  surface's connection at once, not only the one that asked.

  It was intermittent, which is how it shipped in three releases: the assertion fires only in the
  branch that rebuilds the current source ref, never in the one serving a cached one, so probes
  calling TIS off the main thread came back fine. The reliable trigger is the Mail composer, where
  `paste()` and `selectAll()` send single-character shortcuts — exactly the key names that miss the
  position-keyed table and fall through to the layout. Named keys never touch TIS, so most driving
  looked healthy.

  The TIS half now runs main-thread-only behind a `dispatchPrecondition`, warmed at launch before
  the host opens its socket and refreshed when the selected input source changes. The per-call
  lookup is a cache read that asserts no queue, and a caller on the wrong thread now fails in its
  own frame instead of inside HIToolbox on a machine that is only sometimes unlucky.

- **A mail body stopped at its first run, so anything below an inline image was missing.** A
  message whose text is interrupted — a screenshot pasted mid-mail, a file between two paragraphs —
  was read down to its first `text/plain` part and no further. `apple_mail_get_message` returned
  the opening and dropped the rest, and a `body:` search in `apple_mail_search_messages` could not
  match a word that sat below the image. Nothing reported a truncation; the message simply read as
  though it ended early.

  The body is now assembled in document order across the whole tree, with an `[image: shot.png]`
  marker standing where a file separated two runs, and `multipart/alternative` still resolving to a
  single rendering so a plain-and-html message is not emitted twice. A body that came through the
  tag stripper for any of its runs now says so, rather than reporting the type of whichever run
  happened to be first.

  Two parsing faults surfaced with it. A boundary was matched anywhere in the body instead of at
  the start of a line, so `--B` also matched inside `--B2` and flattened a nested multipart into
  its parent's sibling list — harmless while only one part was ever read, a doubled body the moment
  the parts are joined. And `htmlToText` left a `<style>` block's CSS behind as prose whenever the
  closing tag fell outside the scan's read window, which is routine at the window's size and made a
  body search for a font name match a newsletter that never said it.

## [1.20.0] - 2026-09-08

### Added

- **A Chat pane, so the tools can be tried without wiring an editor first.** Until now the only way
  to see Cupertino do anything was to install an MCP client, configure it, and ask it a question —
  three steps before the first sign of life, and the app could only ever describe its servers.
  The new pane under Activity picks a surface, loads as many of its tools as fit, and lets you ask
  in plain words.

  The answers come from Apple's on-device model, which is the only choice that keeps
  `scripts/audit-network.sh` true: the pane adds no network reach, no API key and nothing to send.
  It also works before a licence is entered, because what a licence buys is letting _other_ apps in
  — a self-check is not a relay.

  The calls are real ones. The pane dials the app's own socket with the same handshake
  `cupertino-bridge` sends, so a tool call from here goes to the same supervised child, under the
  same write gate and the same surface switch, and shows up in the Log and Connections panes like
  anybody else's. Tool calls are drawn above the model's prose, with the arguments it invented,
  because the calls are the evidence and the prose is a small model's account of them.

  The on-device model holds 4,096 tokens and Mail alone lists 4,858 tokens of tool schema, so the
  pane cannot offer a surface's tools — only as many as fit. It costs each tool, sorts the ones
  callable with no arguments first (a set of only `get_*(id)` tools gives the model nothing to open
  with), fills a 1,800-token budget greedily, and says in the header what it spent and in the picker
  what it left out. `make chat-check` asserts that arithmetic with no app and no model, and
  `make chat-check-real` puts every shipped tool schema through the same rule — all 131 of them
  convert.

  A question may make six tool calls, and a reply is capped at 400 tokens. Neither is tidiness:
  a model looping on a failing tool would otherwise spend six minutes of call deadlines before
  anybody could type again, and a model that starts enumerating fills the window, overflows, and
  gets silently trimmed — so the only symptom is a conversation that has forgotten its own
  opening. Stopping a reply ends the turn immediately and drops the stopped question from what
  the model remembers, which the row says out loud.

  With writes enabled for a surface, the pane honours it: the model can change your data, behind an
  acknowledgement that names the surface and gates the Send button.

- **A client that already fetches tool schemas on its own is never fronted.** "Load tools on
  demand" reads as a decision about a surface, but a surface feeds every wired client at once, and
  they do not agree about what they need. Claude Code and Claude Desktop both load an MCP server's
  schemas only when they are about to use them, so fronting either paid the facade's whole cost to
  buy back only the tool names — and worse, their own tool search then indexed the facade's four
  generic entries instead of the surface's twenty real ones.

  Cupertino now writes `--client=<id>` beside `--server=<id>` when it configures a client, so the
  host knows which config a connection came from and can leave those two alone. Which clients
  defer is an allowlist backed by evidence, with a per-client override
  (`defaults write … defersSchemas.<client> on|off`) for when it is wrong in either direction. An
  unrecognised client, or a config written before this existed, does not defer — the behaviour
  every client had before. Existing wirings are not invalidated: the staleness check compares the
  command and never the arguments, so nothing needs re-configuring, though a client that has not
  been re-configured carries no id until it is.

- **A listing too small to be worth searching is served whole, whatever the switch says.** A
  facade costs its own declarations and buys back only what the real listing would have cost, so
  below a certain size the trade is a loss that looks exactly like a working facade. A surface is
  now fronted only when its listing has at least twice as many tools as the facade replacing it
  **and** costs at least twice as many bytes. Measured with writes on, Contacts (7 tools) and
  Messages (8) fail the first test at 1.4x and 1.6x while passing the second at 2.6x and 3.8x —
  which is why both terms are needed: a handful of fat schemas outweighs a facade made of prose,
  so a floor counting bytes alone would front them and buy nothing but a coarser permission
  prompt.

## [1.19.1] - 2026-09-08

### Fixed

- **`apple_safari_read_page` returned a single-page app's pre-boot shell, forever.** The extension
  captured a page once, at `document_idle`, and again only after a route change — before a
  single-page app has rendered anything. The only capture of x.com was therefore its loading shell:
  an empty `<title>` and the static "Something went wrong … privacy related extensions" block X
  ships in every response, easy to misread as a real error rather than an uninitialized page. The
  store is keyed by URL, so that snapshot was the **permanent** answer for the page; no amount of
  waiting before `read_page` improved it, because nothing ever captured a second time.

  The content script now re-captures once the page settles: a `MutationObserver` fires after the DOM
  holds still for 500ms, with a 5-second deadline for pages that never go fully quiet — a live
  timeline (video, ads, ticking timestamps) would otherwise never trigger a debounce on its own. A
  route change reuses the same watcher instead of a fixed delay, and a settled capture identical to
  the one already sent is skipped rather than resent.

## [1.19.0] - 2026-09-08

### Added

- **`apple_desktop_hover`, because a click is not a pointer.** The desktop surface could press,
  click, type and read a tree, and still could not make a tooltip appear. `click` posts a press and
  a release and nothing in between, so a tracking area sees a button go down inside it having never
  seen the pointer arrive — which means every control that only exists under the cursor was
  unreachable: a tooltip, a hover readout, SwiftUI's `onContinuousHover`. Driving a chart's hover
  band is what found it, and the workaround was a throwaway `CGEvent` script outside the repo.

  Addressed by `handle` in preference to a coordinate, and for a sharper reason than the other
  verbs have. A point from `ui_tree` was true when the walk ran; a window that has moved since — and
  one being driven moves often — leaves it aimed at bare desktop, where a hover **misses in
  silence**. There is no control to fail to press and nothing to report, just a readout that never
  appears. So the handle form re-reads the element's frame at call time. It also brings the target
  application forward first and refuses to post if it did not come, because a hover is delivered
  only to the frontmost application; the same reasoning the simulator surface already applies to a
  tap.

  It is the first verb here that is refused on account of the person at the keyboard. A hover takes
  the physical pointer for as long as it sweeps, which is worse than a click rather than better, so
  it declines while somebody is using the Mac. The check could not be `secondsSinceUserInput()`
  alone: that reads `.combinedSessionState`, which counts Cupertino's own events, so a plain idle
  test would have refused every hover after the first — biting hardest when the agent is working
  alone, the case it exists to allow. The driving indicator already knows whether the last input was
  ours, and the idle floor sits under its linger so a sequence composes. The reading is returned
  with the answer, for the before/after comparison `apple_desktop_user_activity` describes.

  Annotated non-destructive and idempotent, unlike `click`: moving the pointer twice to the same
  place leaves the same state and presses nothing.

- **The simulator surface introduces itself on connect.** A client loads the `initialize` result's
  `instructions` without being asked to; the guide resource is pull-only and goes unread unless
  something names its uri, which is the wrong shape for the handful of facts that change a caller's
  very first move. `InProcessRPC.dispatch` takes an optional instructions string and omits the key
  entirely when it is nil, so a surface that declares none answers byte for byte as it did before.
  Simulator declares a short one — only what changes that first move — and points at the guide for
  the rest.

### Changed

- **The role-filter guidance was drawn from Catalyst apps alone.** The advice about filtering
  `apple_desktop_find_elements` by role came from a sample where controls report as
  `AXGenericElement`, `AXStaticText` and `AXImage` far more often than `AXButton`. That is true of
  Catalyst and was overstated as the norm. Re-measured across 21 regular apps: Catalyst still misses
  about 80% of them (Maps, Messages, Calendar, System Settings), while AppKit and plain SwiftUI apps
  miss only about a fifth, and widening the filter to the whole button family clears most of that.
  The rule does not change — the stragglers are exactly the clickable heading or row a caller cannot
  predict, and asking for pressable costs nothing — but the tool description and `docs/desktop.md`
  no longer claim the miss rate is typical.

### Fixed

- **`apple_desktop_activate` was refusing every target, and it was never a permission.** Cupertino
  is an `LSUIElement` broker nobody ever clicks, which since macOS 14 is on its own enough for
  `NSRunningApplication.activate()` to refuse — whatever the target, and with no grant that changes
  it. Measured on macOS 26.6.2: refused for `com.apple.mail` and `com.apple.finder` alike when
  called from Cupertino, while the same `activate()` on Mail from a freshly launched command-line
  process returned true and moved the foreground. `.activateIgnoringOtherApps` is not the way out
  either, having been deprecated and a no-op since macOS 14.

  When LaunchServices says no and the app holds Accessibility, the driver now sets `AXFrontmost` on
  the target's application element instead — measured raising Mail from behind another app with
  `err=0`. Either path is then checked against the window server's own `frontmostBundleId` rather
  than the return value of the call that did it, because activation is asynchronous and a caller
  that posts a keystroke before it lands types into whatever was already in front. That check is
  what `apple_desktop_hover` leans on when it declines to post into an application that did not
  come forward.

## [1.18.0] - 2026-09-07

### Added

- **What changed, readable after you have already updated.** Release notes existed in exactly one
  place a user could reach: the sheet Sparkle puts up while it asks permission to install. That
  sheet is gone the moment you press Install, which left the one person most likely to want them
  — somebody who has just replaced an app holding Full Disk Access — with nowhere to look but
  `CHANGELOG.md` on GitHub. Settings has a **What's New** pane now, beside Updates, because the
  two are halves of one question: what did this build change, and is there a newer one. General
  keeps the version and the build number, which answer _which_ build this is — the question you
  ask with a bug report open, not the one you ask after updating.

  It is generated, not bundled. `make changelog` compiles the last five releases of
  `CHANGELOG.md` into `Changelog.swift` the same way `make surfaces` compiles `surfaces.json` into
  `SurfaceCatalog.swift`, and `changelog-check` fails CI if the two drift — so the notes in the
  app are the notes in the repository, or the build goes red. `### Internal` sections are dropped
  at generation time rather than hidden at render time, so repo-facing prose never reaches the
  binary. `[Unreleased]` is emitted separately and shown only in a Debug build, which matters here
  because CI asserts only that a `## [<version>]` section exists, not that it is the top one.

  The parse behind it is shared with `changelog-notes.mjs`, which renders the appcast, so the two
  cannot disagree about what a bullet is — and the appcast's own guards, on a missing section and
  an empty one, stay where they were. `scripts/lib/changelog.test.mjs` is written against the
  shapes this file actually contains rather than tidy examples: a bullet with no bold headline, a
  headline with a code span inside it, prose between a `###` heading and its first bullet, and a
  freely named section like `### Note for 1.0.0 users`. One assertion is deliberately about code
  spans rather than the word "undefined", because 1.3.0's prose is _about_ a field that read back
  as `undefined` and the blunt check fails on a correct render.

  Entries whose bold lead is a whole sentence get it pulled onto its own line; entries that bold
  only the subject and run on — "…**filled the page**, because the text column pass ran to the
  limit" — are left as one flowing paragraph, because splitting those puts a line break before a
  comma.

  Anything that shipped since the version you last read is marked, and says so from the menu bar
  panel and the sidebar footer as well as in Settings — once, until you look. A fresh install is
  treated as caught up rather than greeted with five unread releases.

### Fixed

- **The Simulator's tab bar was there all along; the walker could not see it.** `docs/simulator.md`
  recorded the tab bar as "genuinely childless, not merely unwalked": every children attribute on
  the `AXGroup` answers 0. That was measured correctly and concluded wrongly. Hit-testing the
  group's frame returns four `AXRadioButton`s, each naming that group as its `AXParent` and each
  taking `AXPress` — the edge is one-way, the children know the parent and the parent does not
  list them. A walk that descends only `AXChildren` stopped there and reported the walk complete,
  which is worse than a truncated one because nothing said so.

  `AccessibilityDriver.walk` now sweeps the frame of a container whose children link is empty with
  `AXUIElementCopyElementAtPosition`, keeps every distinct hit whose parent chain leads back to the
  container, and walks those as its children; `apple_desktop_expand` and
  `apple_simulator_ui_tree` on such a handle do the same. The answer carries `recovered` when it
  happened. On the screen that found it the walk went from 8 elements to 17: the tab bar's four
  items and, from a navigation bar with the same broken link, a heading, a search field and three
  toolbar buttons. Measured across seven Mac apps first: a hit-test costs 0.3–3 ms and a whole
  tree holds at most five containers that qualify, so the sweep runs on every walk rather than
  behind a switch.

  The part worth knowing as a caller: the recovered tab items carry their SF Symbol name as `id`
  (`leaf`, `checkmark.circle`, `calendar`, `cross.case`), which does not change with the device's
  language. WebDriverAgent gives the same tabs no identifier at all, only the translated label —
  so on this one point the Accessibility lane addresses more stably than the runner does. The
  tool descriptions say so, and the sentence that called the tab bar an empty container is gone.

- **Turning on "Reach any application" could remove Screen's capture tool rather than widen it.**
  The `surface` argument's `enum` IS the scope, so lifting the gate has to lift the constraint —
  but it did that by setting the key to `nil`, and `"enum": null` is not valid JSON Schema. A
  client that validates the tool list drops the whole tool instead of reporting the fault, so the
  switch meant to broaden capture silently took it away. The key is omitted now when the gate is
  off. `screen-check` asserts on the serialized bytes, because a `[String: Any]` lookup reads an
  absent key and a null one identically — which is exactly why the check it already had passed.

### Security

- **`find_codes` says which service delivered a code, because `confidence` cannot.** iMessage is
  authenticated against an Apple ID; SMS and RCS sender IDs are not, and can be forged — the `From`
  on a text is a routing hint the sending network fills in, not a credential. `confidence` measures
  how cleanly a code was extracted from the message text, and all of that text is
  attacker-controlled, so a spoofed SMS naming a domain scores `high` exactly like a real one;
  `ageSeconds` does not help either, since a planted code is fresh. Every match now carries
  `service`, and the tool description says what it does and does not mean. Deliberately **not**
  done: filtering or down-ranking SMS matches. Genuine codes arrive overwhelmingly that way — this
  store holds 796 SMS handles against 265 iMessage and 15 RCS — so the point is not to discard
  them, it is not to treat a code as proof of anything.

## [1.17.0] - 2026-09-07

### Added

- **A `simulator` surface.** Simulator.app bridges a simulated device's accessibility tree into the
  Mac's, so an iOS app's own controls are readable and pressable with no WebDriverAgent and no
  runner process — and until now reaching them cost switching Desktop to "Reach any application",
  which opens every window on the Mac to touch a developer's own app. The new surface is served
  in-process, pinned to `com.apple.iphonesimulator` with no switch that widens it, and answers in
  **iOS points**: the device screen is found as the `AXGroup` whose size is the device's point size
  times the window scale, the scale is measured against CoreSimulator's own `profile.plist` rather
  than assumed to be 1, and every `rect` and `point` can be handed to `ios_simulator_tap` unchanged.
  Four read tools and, behind writes, `press`, `tap`, `swipe`, `type`, `key` and `press_button`.
  Deliberately absent: boot, install, launch, screenshots, push and staging, which need no grant and
  belong to `@mgcrea/mcp-ios-simulator`. Measured in [docs/simulator.md](docs/simulator.md): a
  click lands only once the Simulator is frontmost, a drag arrives as a touch pan, and the Simulator
  forwards key codes rather than characters, so typing goes one key at a time on the Mac's layout.

### Fixed

- **A depth-capped walk silently dropped every sibling after the first branch that hit the cap.**
  The depth bound set the same "stopped" flag the node and time bounds do, and the walk returns on
  that flag before visiting the next node — so a depth-1 listing of a window with eleven children
  answered one and named `depth(1)` as the reason, which is true and useless. Found by the first
  simulator probe; the cap is reported and no longer stops anything.

- **A message addressed to a group could be delivered privately to one person.** The send lane
  passed a group chat's first participant as its handle, and the JXA ladder guesses a one-to-one
  chat id from a handle whenever the chat lookup above it throws. Reconciliation then polled the
  group and found nothing, so it reported `pending` — "do not send again" — for a message that had
  been sent, to the wrong recipient. A group ref now carries no handle at all.

- **Every Maps favourite carried a wrong Apple place id, and synced it.** The donor's `ZMUID` is a
  64-bit integer read deliberately as text because a real one is past `MAX_SAFE_INTEGER`; the write
  put it back through a JavaScript number, which SQLite binds as a double. The id landed rounded —
  measured 233 away — in a CloudKit-mirrored store, so it reached every device on the account.

- **A pruned audit log reported itself as tampered with.** Retention drops whole segments, and the
  verifier started every run from genesis, so the oldest surviving record was always a broken link
  and the Activity pane went red saying a record had been removed. It now seeds from the surviving
  segment's own link and reports "verifies from segment N". A mislabelled first segment and a gap
  in the middle are still failures. Retention's 30-day bound also never ran on a Mac that logs a
  few hundred calls a day, because pruning only happened on a 4 MB rotation.

- **A mailbox filter that matched nothing searched everything instead.** An empty set of index
  rowids read the same as "no filter asked for", so a scoped Mail search could return other
  accounts' messages and a per-mailbox count could report the whole archive. It refuses now, naming
  the mailboxes the index actually holds.

- **Notes ignored the account allowlist and the folder argument whenever it could read the store.**
  Both failed open, and only on machines with Full Disk Access — which is exactly where they
  matter. Both now take the slower Apple Events lane rather than answering with what was not asked
  for.

- **Date arguments were parsed six different ways, and three of them were wrong.** An unreadable
  date became `NaN`, which SQLite binds as `NULL`, so Mail answered a date written in words with
  zero results and no error. A bare day meant UTC midnight in some places and local midnight in
  others. An upper bound naming a day excluded that whole day. `2026-02-30T09:00` silently became
  2 March. There is one grammar now, in core, and it refuses what it cannot read.

- **Mail's composer waited on the wrong signal, and asked the wrong object who had focus.** Two
  fixes from before this release: the readable state is not ready when the window appears, so the
  focus is polled; and focus is a property of the application, not of the element being addressed.

- **`find_codes` could miss a code that was right there.** Its limit capped the messages scanned
  before the user's own replies were filtered out, so an ordinary few minutes of conversation
  pushed the code off the page. Direction is now a database predicate, and the limit applies to the
  codes returned.

- **Messages search returned nothing recent once older results filled the page**, because the text
  column pass ran to the limit before the archived-blob pass got a look — and every message since
  March 2026 lives only in a blob. The two passes are merged by date now.

- **`update_event` ignored `end` and `durationMinutes` unless `start` came with them**, reporting
  success and changing nothing.

- **Contacts' diagnostics said the surface registers no mutating tool**, while two have been
  registered behind its write flag.

- **A search could invalidate the element handles it had just issued**, because the handle store
  emptied itself at capacity while a search was still filling it.

- **An attachment whose name is not ASCII could be neither listed nor saved.** A filename is the
  one MIME parameter that routinely is not ASCII, and it has two encodings; neither was handled.
  One returned nothing, so the attachment was reported as having no filename at all; the other
  came back verbatim, so saving it wrote a file literally named `=?utf-8?Q?...?=`.

- **Safari reported when a page was first visited using only the visits inside the window asked
  for**, while the visit count beside it stayed the page's lifetime total. A search of last week
  said a page had been first visited last Tuesday when it had been open since 2019.

- **A full page of calendar events was indistinguishable from a quiet week.** The existing
  truncation flag is about how far the store's expansion reaches, so a dense day answered with the
  default fifty read as the whole day. There is a `hasMore` beside it now.

- **Counting messages by a phone number only worked if you spelled it the way the store does**,
  while sending to that same number resolved it properly — in the same server, against a
  description promising both spellings work.

- **Mail grouped by UTC days while filtering by local ones**, so a message that arrived at 23:30
  counted against the next day.

- **A wedged server was never cleaned up.** Closing its input is a request to exit, and one that
  ignored it held a thread, three pipes and a process for as long as the app ran.

- **A malformed request got no answer at all** from the three surfaces the app serves itself, so a
  client that sent broken JSON waited forever instead of being told.

### Changed

- **The driving notice is an on-screen panel, not a menu bar badge.** See the correction under
  1.16.0: the badge could never render. The panel does not take focus and does not steal a
  keystroke from the sequence it is reporting on.

- **Simulator.app is a brokered application.** The `simulator` surface's entry in the manifest puts it
  into the set Desktop reaches without "Reach any application" and Screen can capture, by design;
  the Desktop guide's paragraph about it is no longer gated on the reach and sends a caller to the
  `simulator` surface for iOS-point coordinates. Every "the eight applications Cupertino brokers"
  string now says nine.

- **The Desktop guide's writes-on line names all eight driving verbs.** It listed six; `focus` and
  `activate` were registered and unmentioned.

- **Walk bounds have a ceiling**, so a budget of an hour cannot hold a session thread for one.
  `find_elements` also declares the `window` argument it has always honoured.

- **The handshake has a deadline on the app's side too.** A process that connected and sent nothing
  used to hold a thread and a descriptor until it exited.

- **Notes and Reminders listings say when they were cut short.** `apple_notes_list_notes`,
  `apple_notes_search_notes`, `apple_reminders_list_reminders` and
  `apple_reminders_search_reminders` now answer with an object — `notes` or `reminders`, plus
  `source` and `hasMore` — rather than a bare array. **This changes the output shape of four
  shipped tools.** A caller that indexed the result directly has to read the named field instead.

  The reason is that all four truncated silently, and two of the three bounds involved are nothing
  the caller asked for. The Apple Events lane stops at its own cap (200 notes, 500 reminders)
  regardless of `limit`, because a bulk read costs about 700ms per property whatever the library
  size — so asking for 500 and receiving 200 was indistinguishable from asking for 500 and there
  being 200. The Reminders index lane over-fetches from SQL and applies the date, flag and priority
  filters afterwards in JS; when those reject nearly everything, the window runs out before the
  page fills and the answer comes back short. `hasMore` reports that more matched than the page
  carries; a `note` field appears only when a lane bound rather than `limit` is what ended the
  list, so it names something the reader can act on. Both diagnostics tools now report the cap.

### Security

- **`click`, `type` and `key` now light the driving notice.** They are the most invasive verbs
  here — landing at a screen point, or in whatever is frontmost — and they were the only ones that
  did it without saying so.

- **The application support directory is 0700**, and an existing one is tightened rather than left
  as it was found. The socket is created under a private umask rather than narrowed a moment later.

- **Saving an attachment no longer checks and then writes**, which was two steps with a window
  between them, and it refuses a bad destination before doing the work rather than after.

- **A failed audit write is reported instead of swallowed**, so a full disk stops looking like
  tampering after the fact.

### Internal

- CI runs the Desktop server's own check, which is the only gate on its refusal paths, and a
  release is refused if the CHANGELOG has no entry for the tag.
- `dispatch-check` compares tool lists as canonical JSON. It compared the wire text, and Swift seeds
  a dictionary's hashing per instance, so two identical lists differed at byte 22: the "a gate
  changes something" assertion passed for free on every gated surface, and the "no gate changes
  nothing" assertion failed on the first surface without one. It also pins that nothing — no gate,
  no lent scope — moves the simulator surface's reach, and CI runs `simulator-check`.
- The README check now reads the per-surface tool tables and the prose under them, not just the
  Surfaces table. Eleven registered tools were missing, and Safari's section still called the
  surface read-only while registering five write tools.

## [1.16.0] - 2026-09-06

### Added

- **Mail's composer runs on Cupertino's own Accessibility driver now, behind one grant instead of
  two.** Reply and forward reached the composer through System Events, which costs a second TCC
  grant — Automation to System Events — on top of Accessibility, and 47.4 ms per attribute read.
  Driven natively the same reads cost 0.202 ms. Both grants always had to be given; only one of
  them has to exist.

  The split between the two halves is forced rather than chosen: a JXA object reference cannot
  outlive the `osascript` process that made it, so opening and addressing the draft stays an Apple
  Events call and returns the subject, which is what the native half finds the window by.
  Everything after — the paste, the read-back, the send — is Accessibility. That makes the send
  command-shift-D rather than the button named "Send", which is correctness rather than
  convenience: a French Mail says "Envoyer" and the shortcut is not localised.

  **System Events stays as the fallback**, because the npm packages are published artifacts that
  have to keep working with no Cupertino on the machine.

  One behaviour is deliberately given up and reported rather than hidden. The System Events path
  discards a composer when a paste provably did not land, so a retry is safe. This one cannot:
  closing an unsaved composer raises a save sheet whose buttons are localised, and pressing a
  button by a name that is only right in English is worse than pressing none. A failed compose now
  leaves the window on screen and says so — strictly safer, since nothing anybody wrote is
  destroyed, and strictly less tidy.

- **Maps can reach the objects its SQL lane cannot.** `apple_maps_save_place`,
  `apple_maps_remove_saved_place` and `apple_maps_add_place_to_guide` drive the place card through
  the same driver. They do not replace the store lane and could not — pressing Add lands an unfiled
  saved place and never touches a favourites row — but they reach the Places library and guide
  membership, the second of which was listed as unbuilt. Reading the guides beats the store's own
  answer: eleven guides came back live where `apple_maps_list_collections` reports ten.

  **Filing into a guide works and cannot be verified, so the tool refuses to claim it.** Pressing a
  row does select it, and nothing in the tree says so — the label carries a stale count that reads
  identically before and after. So it returns `filed: "unverified"` and says it must not be
  reported as done.

  Registered only when Cupertino is hosting the server, since the Accessibility grant belongs to
  the app.

- **Four more Desktop verbs, three of them the kind whose absence makes a write land somewhere
  else.** `focus` — raising a window is not focusing a field, and the keystroke that follows goes
  wherever the focus actually is, so it reads the focus back and reports whether it took.
  `activate` — synthetic keystrokes are posted to the session and land in whatever is frontmost, so
  `type` and `key` against a named app need this first. `get_attribute` — for the one field a
  caller needs that the walk's fixed set does not carry. And `user_activity`, below.

- **The Mac says when it is being driven, and notices when somebody else is using it.** Driving is
  the one capability here that competes with the person at the keyboard: a synthetic keystroke goes
  to whatever is frontmost and a click goes to a screen point, so somebody typing during a sequence
  does not slow it down, it corrupts it.

  `apple_desktop_user_activity` reports seconds since a person last touched the machine. It reports
  _when_, never what — no key, no position, no content — which is why it needs no grant and
  registers as a read. Measured against how long a sequence took, that figure separates "they typed
  just before we started" from "they typed into the middle of it", and every refusal in the Mail
  and Maps lanes now appends the finding when there is one. It stays silent when the machine was
  quiet, deliberately: "nobody touched it" invites the reader to stop looking.

  It exists because of a misdiagnosis rather than a theory. Three Maps failures were blamed on
  interference and turned out to be bugs in the lane; one was blamed on the lane and turned out to
  be interference.

  A menu bar indicator lights while an interface is being driven, and the popover says which app.
  macOS supplies an indicator for the microphone and the screen; it supplies none for
  Accessibility, which is the wider grant. It expires rather than being switched off, because
  nothing tells the app an agent has finished and an explicit end would leave it lit forever the
  first time a client disconnected mid-sequence.

  **Correction, added after release: the badge described above never appeared.** A menu bar item's
  button cannot be recoloured while its window is closed, which is the only state it is ever in.
  What actually shows the notice is an on-screen panel, added in Unreleased below.

### Changed

- **A node server can borrow the app's Accessibility driver over the socket it already has.** This
  is what lets Mail's composer run natively without anyone switching on the Desktop surface — the
  consent governing Mail's own window is Mail's — while equally not escaping Mail being switched
  off. The handshake line naming the borrower is a claim and nothing rests on it: `LOCAL_PEERPID`,
  answered by the kernel and unspoofable by the peer, is what turns "I am the mail server" into a
  check. Without it any same-user process could borrow the app's grant.

- **Desktop's reach is a value now rather than a switch**, so it can be narrowed as well as
  widened. A borrowed driver is pinned to one bundle id, and no user-facing gate can move it. The
  tool descriptions get a real third branch rather than folding it into the brokered wording — a
  description promising the brokered set to a caller that can reach one app is an invitation to try
  the other seven and collect a refusal each time.

### Fixed

- **`apple_desktop_key` could have quit Mail with an unsaved composer open, silently, and only for
  people not typing on a US layout.** It shipped with a table holding no letters at all, so
  command-V could not be expressed. The obvious repair is the US map, and it is destructive: a
  `CGKeyCode` names a physical position, not a letter. Measured on an AZERTY Mac, `a` resolves to
  12 and `w` to 6, which in the US table are `q` and `z` — so "select all before pasting a reply"
  would have sent command-Q. The map is built by asking the current input source what each of the
  128 codes produces, and cached on the input source id so switching layout rebuilds it.

- **`apple_desktop_find_elements` reported `matched` from the whole walk instead of the filtered
  set** — one control found and an answer saying 136 matched, which reads as a truncated result and
  is precisely the confusion the field was added to prevent. The byte cap was wrong the same way,
  measured against elements that were never going to be sent.

- **`apple_maps_diagnostics` reported that the server registers no mutating tool while it registers
  two**, and had been wrong since the write lane shipped. Diagnostics is the one thing this repo
  says must never lie. It now reports the real lane: URL-scheme seeding, raw SQL, the Recents side
  effect and the CloudKit blast radius, keyed on whether writes are on.

- **The "Load tools on demand" control was drawn on three surfaces where it did nothing.** Desktop,
  Screen and Sound are served in process, and the facade reaches a server through the spawn path's
  environment, which an in-process server never reads. Moving the picker changed nothing, which
  reads as a bug in the facade rather than in the card. It is gated on the node runtime now.

- **`make desktop-check` counted a check that had vanished.** A case added for `matched` was
  written so that on a machine without Maps it did not fail — it disappeared, and the suite went 51
  to 50 while still printing "passed". Skips are counted and named now. The count is the only line
  most people read.

- **Three findings this repo had published are retracted, having been measured wrong.** A
  background application's menus _do_ open — the original write-up was a single A/B with no
  repetition and no control; re-run as six alternating trials the menu opened every time in both
  conditions. What actually governs it is the session boundary: closing the connection dismisses an
  open menu. Safari's page text was called "an absence rather than a price" on a census that was
  measuring System Events; natively the same Safari has one web area, 26 links and 10,735
  characters. And a Maps delete does not alternate between taking effect and raising an alert —
  both shapes are real and a driver must handle either, not expect them to take turns.

  The retractions are kept in full rather than quietly deleted, because how each was got wrong is
  more useful than the answer.

## [1.15.0] - 2026-09-06

### Added

- **Cupertino can drive any app on the Mac now, not only the seven it brokers.** The new Desktop
  surface reads and operates interfaces through the Accessibility API: list what is running, walk a
  window's element tree, find a control by name, press it, expand a disclosure. It is a capability
  rather than a broker — there is no target app, and it reaches whatever is in front of you.

  This lane had been closed three times here, on numbers that were measuring something else. Every
  Accessibility measurement this project took before it went through `osascript` and System Events,
  one Apple Event per attribute, so the 33.6 ms round trip in the Safari notes and the ~14 s place
  card in the Maps notes were the price of the transport rather than of the API. Called natively the
  same Maps card walks in 0.177 s, and 13,960 nodes across seven apps average 1.24 ms a round trip.
  86% of pressable elements carry an identifier, title or description, so a control is addressed by
  name rather than by guessing at coordinates.

  **It arrives switched off, with its writes gated,** the way Screen and Sound do. The Accessibility
  grant is per-process and all-or-nothing: it hands over every window on the machine, far past
  anything Cupertino is asked to broker, so it is switched on by the person who wants it rather than
  found already on.

- **A tool list can be traded for a searchable index now.** Listing every tool across the eight
  servers with writes on costs ~106 KB — roughly 26.5k tokens, paid by every client on every
  connect, whether or not one tool is ever called. `*_LAZY_TOOLS`, off by default, swaps the list
  for `search_tools`, `describe_tool` and `call_tool`, plus a separate `call_write_tool` when writes
  are on, so a host's read/write permission boundary survives the facade rather than collapsing into
  one anonymous name. `diagnostics` stays eagerly listed, since it is what every surface guide
  points at first on a refusal.

  In the app it is a per-surface **Load tools on demand** control, defaulted app-wide in General and
  overridable in each surface's Access card. Activity still names the tool that actually ran —
  `apple_mail_send_message`, not the dispatcher that carried it.

### Changed

- **Every tool listing is 4.6% smaller, on every server and without opting in to anything.** The MCP
  SDK stamps a generated `"$schema"` key onto every `inputSchema` and `outputSchema` it emits, and
  nothing in the protocol ever reads it back. It is dropped from the outgoing listing now.

### Fixed

- **The Maps notes no longer describe a favourite that never got written.** Four claims there had
  been read off read-only dumps of the interface; pressing the control for real falsifies all four.
  It opens a naming sheet instead of writing a favourite, what lands is an unfiled saved place
  rather than a favourites row, the control is not a toggle, and the state bit lives on the sibling
  button beside it. Only the addressing claim survived.

- **The website describes what actually ships now.** Desktop was missing from the surface list
  entirely; the whole list sat under "each surface is its own npm package", true of only eight of
  the eleven; and the menu-bar mock captioned every row "automation allowed", including Maps and the
  three capabilities, which send no Apple Event at all. The site reads `KIND`, `USES_APPLE_EVENTS`
  and `SUPPORTS_WRITES` generated from `surfaces.json` now, so a card or a caption cannot drift from
  the manifest again.

- **The pricing note no longer promises a ladder that was retired.** The surface list claimed that
  adding a surface raises the price, and `docs/licensing.md` carried the promise and its retraction
  in one document — a table still saying "rising with the surface count" above a section describing
  the ladder as retired. The price stayed flat across the whole 1.x line through three new surfaces,
  and listing one commits to support at the price already paid.

## [1.14.0] - 2026-09-04

### Changed

- **Screen and Sound arrive switched off.** Every surface that brokers an Apple app is on when
  Cupertino is installed; those two now are not. Their grants are the ones that do not stop at the
  surface being brokered — `kTCCServiceScreenCapture` is per-process and sees every window on the
  display, and the microphone hears the room, neither scoped by macOS to the thing Cupertino is
  asked for. A capability that reaches that far past what it brokers should be switched on by the
  person who wants it rather than found already on.

  The default is per surface now, `defaultEnabled` in `surfaces.json` and generated into
  `Surface.all`, rather than the constant `true` that `SurfaceSettings.isEnabled` and three
  `@AppStorage` initialisers each spelled out on their own. A surface added later declares what it
  should be in the same manifest entry that declares everything else about it, and the app and the
  relay cannot drift into disagreeing about which surfaces exist.

  **On a Mac where they are on today, they go off.** Neither ever wrote a `surfaceEnabled` key —
  1.8.0 and 1.11.0 shipped them on by absence — so an untouched switch now reads the new default.
  The entries already in a client's configuration stay there, flagged in that client's pane as
  naming a switched-off surface, until the next Configure takes them out. Switching either surface
  back on in the surface list restores it and rewrites the entry.

### Fixed

- **Visual Studio Code is actually wired now.** 1.13.0's notes announced it and the build did not
  carry it: the `vscode` entry never reached `ClientWiring.swift` before that release commit, so the
  client that had just been taken off the paste-a-command list was on no list at all. It is there
  now, merged into `~/Library/Application Support/Code/User/mcp.json` — strict JSON under `servers`,
  written by VS Code itself, and not the JSONC `settings.json` the two files were conflated as.

- **The website's buttons no longer flash blue before the page finishes loading.** The design tokens
  sat in the last 13% of a 33 KB stylesheet, and Safari paints from a partially parsed sheet at
  around 250 ms, so on a cold load every colour var resolved invalid and the buttons rendered in the
  browser's link blue. Tokens are their own file now, imported first.

## [1.13.0] - 2026-09-04

### Changed

- **Visual Studio Code is configured with one click, not a pasted command.** It was held back on
  the grounds that its config is JSONC and re-serialising it would delete somebody's comments. That
  was a mix-up between two files: `settings.json` is the JSONC one, and `User/mcp.json` — where VS
  Code actually keeps MCP servers, under a `servers` key rather than `mcpServers` — is strict JSON,
  written by VS Code itself.

  The residual worry does not survive being looked at either. Every write begins with a read and
  `JSONSerialization` throws on a comment, so a file somebody has commented reads as unreadable and
  the write refuses. It fails closed: it cannot strip a comment it cannot parse.

- **ChatGPT & Codex is configured with one click too, and `~/.codex/config.toml` is spliced rather
  than re-serialised.** That file is the one config here that is genuinely not safe to round-trip —
  twenty-nine `[projects."…"]` tables, a `[features]` block and a multi-line string full of
  markdown on the machine this was written against. `ClientWiringTOML`, ported from Bastion,
  replaces the lines that hold MCP servers and quotes every other byte verbatim, so a wire produces
  a diff with one hunk in it and an unwire gives the file back exactly.

  It also gets what a pasted command could never give it: a real status. The row now reports
  `configured`, `incomplete` or `points elsewhere` like every other client, and it reports the one
  thing no JSON client can — `enabled = false`, which Codex honours and which the ChatGPT app is
  reported to set on servers it did not expect. An entry in that state still points where it
  should, so it audits as configured while Codex runs none of it; the row says so.

- **The row is called "ChatGPT & Codex" rather than "Codex CLI"**, because the ChatGPT app, the
  Codex CLI and the Codex IDE extension all read that one file — the ChatGPT app bundles the Codex
  binary and names it in `CODEX_CLI_PATH`. The old name sent somebody who had installed only
  ChatGPT looking for a row that was already there.

  The reason recorded for ChatGPT having no row of its own was also wrong, and is corrected: it did
  not "take remote HTTP connectors only and cannot spawn a local stdio server at all". Connectors
  are remote-only; the Codex lane inside the same app runs local stdio servers and ships three of
  its own in that file. It has no row because it is not a separate client.

- **`apple_mail_query` is on every mail server now, not only the read-only ones.** It was held back
  on budget grounds — a tool costs listing tokens on every connect, and this one had to prove it
  saves more than it costs — and the measurement in [mail-query.md](docs/mail-query.md) settled
  that a while ago: 64x on a grouped question, against a ~716-token listing.

  What the budget argument missed is that `allowWrites` is a per-surface switch, so the only way to
  reach a lane that reaches nothing but the index was to give up send, reply, move and delete for
  Mail across every client at once. Nobody makes that trade, which made the tool invisible to
  almost everyone — including the website, which has been listing it as a plain read tool.

- **Client rows show the editor's real icon instead of an SF Symbol.** Cursor, VS Code and every
  other row in the sidebar, the client detail header and Settings' automation table now draw the
  installed app's own icon, looked up by bundle id or by path. `SurfaceIcon.swift` becomes
  `AppIcon.swift` and the lookup is shared, so surface icons and client icons stop being two
  unrelated pieces of code that happened to render the same size.

  Two knock-on fixes. Cursor's fallback symbol moves from the chevron-brackets glyph to
  `cursorarrow`, because the brackets now belong to VS Code and having both wear them was the
  reason the fallbacks read as interchangeable; and ChatGPT & Codex gains a bundle id
  (`com.openai.codex`) so its row can resolve to a real icon rather than being the one client that
  could never have one.

  Lookups are disabled under a screenshot capture. The goldens would otherwise depend on which
  editors happen to be installed on the Mac doing the capturing, which is a gate that fails for a
  reason that has nothing to do with the change under test.

### Removed

- **Nothing has to be pasted into a terminal any more.** With both remaining clients written, the
  copy-a-command lane had no users: the `Recipe` templates, the shell quoting, the two copy
  buttons, the "VS Code has no command that removes a server" paragraph and the `unknown` status
  that existed only because a pasted client could never report one are all gone. Zed and Goose are
  still the reason to remember it existed, and neither is JSON or TOML, so the honest way to add
  them is a third `Wiring` case rather than a snippet maintained blind.

## [1.12.0] - 2026-09-03

### Added

- **A pane per MCP client, in the main window.** The seven clients Cupertino knows about were seven
  rows in a Settings form — a name, a glyph and one button each. They are a sidebar section now,
  and selecting one opens the file: its full path, the entry that would be written for every
  switched-on surface, what is under each of those keys right now, and the servers in that same
  file Cupertino did not write. The dot beside a client in the sidebar and the sentence at the top
  of its pane are the same computation over the same read, so they cannot disagree.

  The reason it is a pane rather than a bigger row: this feature writes files somebody else owns —
  `~/.claude.json` on the machine it was built against holds twelve servers and a hundred project
  blocks — and a form row had space to summarise that in one sentence and nowhere to show it. Ported
  from Bastion, which solved the same problem one repo over.

- **Remove Cupertino's entries.** The other direction of Configure, and deliberately not reachable
  from it: one button writes what is switched on, the other takes out everything `isOurs` claims,
  including an entry left by a copy of the app that has since moved and a key from before the
  `apple-*` rename. Until now nothing removed them at all.

- **Remove… on a server Cupertino did not write.** The last step of moving a hand-configured Apple
  server over: it is running through Cupertino now, and the entry that starts its own copy is still
  there. It refuses a key `isOurs` claims, so it cannot become a second route to the button above,
  and it names the key, the file and the backup before it writes anything.

- **Unwiring a project folder.** Forgetting a folder only ever dropped it from a list in this app
  and left its entries in Claude Code's config, where they went on giving every session opened there
  a tool list nobody had asked for. Forget and Unwire are two buttons now, because they were always
  two acts.

- **`make wiring-check-real`.** The same merge assertions, run read-only against the real client
  configs on this Mac. Fixtures are written by whoever is asserting things about them; the shapes
  that break a merge are the ones nobody thought to fixture.

### Changed

- **Configure refuses to overwrite a server it did not write.** `cupertino-<surface>` reserves a
  namespace precisely so a collision cannot happen by accident — and for as long as nothing checked,
  the accident that could not happen was also the one that would be silently overwritten. The pane
  names the keys and offers to overwrite them anyway; the refusal is the default. Nothing else about
  the write changed: same stamp, same backup, same atomic swap.

- **Settings has no Clients section.** Everything true of one client now lives in that client's pane,
  the way everything true of one surface already lived in its own. The project-folder controls moved
  with it, into Claude Code's pane, since both files they write are Claude Code's.

- **The sidebar puts Activity above Clients**, and is slightly wider. Clients is the only section
  whose length is a property of the machine rather than of this app, and a variable-length list above
  two fixed rows is how Log and Connections end up below the fold on somebody else's computer. They
  did: the first version of this pushed Activity off every window and every marketing plate.

- **A surface's "still listed by N clients" button goes to the client that lists it** rather than to
  a settings pane listing all of them.

### Fixed

- **Every update dialog since 1.1.0 showed literal `###` headings and `- ` bullets.** Sparkle renders
  an appcast item's `<description>` as HTML, and `make appcast` sliced the raw markdown section
  straight into the CDATA — so the release notes shown to someone deciding whether to replace an app
  that holds Full Disk Access were the one piece of this release process nobody could see while
  writing it. `scripts/changelog-notes.mjs` renders the section instead: headings, bullets with their
  continuation paragraphs, bold, italic, code and links, with no dependency. It keeps the guard that
  refuses a version whose CHANGELOG section is missing, and escapes `]]>` so a stray one cannot close
  the CDATA early.

## [1.11.0] - 2026-09-03

### Added

- **`apple_messages_count_messages` — counting, grouped, on the Messages surface.** Totals with a
  sent/received split, and `groupBy` over day, month, chat, handle or direction. It aggregates in
  SQL over every match, so "who do I message most" or "was August busier than July" costs one small
  result rather than a page of conversations tallied by hand — and past the first `limit`, tallying
  a listing does not merely cost more, it returns the wrong number.

  It is the counting half of Mail's query lane and deliberately not the rest. Projection was
  dropped: `select` pays on mail because a mail row is metadata around a small payload, while a
  message row's bulk is its text. Per-chat totals were already there, from the `COUNT()` behind
  `apple_messages_list_chats` — so the groupings that ship are the ones that tool cannot answer, of
  which `handle` is the one worth having: a person can hold several conversations, and only this
  adds them together.

  **There is no text filter, and that is a boundary rather than an omission.** Message bodies from
  March 2026 onward live only in `attributedBody`, which is why `search_messages` carries a
  JavaScript decode pass. No `GROUP BY` reaches inside a blob, so a counted text filter would be
  right for 2016-2025 and quietly wrong for everything since, with nothing on the result to say so.
  What this lane counts, it counts completely; anything about what was said stays with the search
  tool.

  Two traps are pinned by tests: tapbacks are excluded by default (2,788 rows that nobody typed),
  and every count is `COUNT(DISTINCT m."ROWID")`, because the chat join is one row per
  (chat, message) pair and a message filed in two chats would otherwise count twice. Day and month
  buckets are LOCAL calendar dates — texting peaks after midnight, and a UTC bucket moves those
  messages into the previous day. Mail's buckets are still UTC; `docs/messages.md` lists aligning
  them as open.

### Changed

- **The footer's "More apps" column lists three siblings rather than one.** Bastion, DevPulse and
  D1Explorer, each with a one-line blurb as its `title`. A single link beside four full columns read
  as an unfinished list, and three is a short recommendation rather than a link farm: every one of
  these is an `mgcrea.io` subdomain, and a full mesh between all nine would be the latter. The list
  is its own `FOOTER_APPS` constant, kept apart from the `SIBLING_APP` that feeds the homepage card
  — the two are sized for different places and were drifting toward one shape that fits neither.

### Fixed

- **The Sound pane advertised the Screen surface's tools.** The Capabilities card does not keep a
  list of its own — it asks the server and renders the answer, which is what lets it demonstrate
  that a gated tool is never registered rather than refused later. For the two surfaces the app
  hosts itself it asked `ScreenServer` for all of them, so Sound's pane listed
  `apple_screen_list_targets` and `cupertino://screen/guide`, and switching **Allow microphone
  recording** on made `apple_screen_capture_surface` appear, because the gate was read by position
  rather than by ID. The write flag was accepted and then dropped, so `apple_sound_set_volume` could
  not have shown up even once the right server answered.

  Only the card was wrong. `ServerHost` dispatched correctly the whole time, so a real MCP client
  always reached the right server — which is also why nothing caught it: `make screen-check` and
  `make sound-check` each drive one server directly, and both servers were fine.

  Which server serves which surface, and what each one has to be told, now lives in one place
  (`InProcessServers`) used by both the host and the card, and `make dispatch-check` asserts that
  every in-process surface answers under its own name with its own `apple_<id>_*` tools and
  `cupertino://<id>/*` resources, under every combination of the write flag and its gates.

- **`docs/sound.md` named a `play` tool that was never built**, and left `diagnostics` off the same
  row. `afplay` went with it: nothing shells out to it, so listing it as part of the free half's
  lane described a capability the surface does not have.

## [1.10.0] - 2026-09-02

### Added

- **`apple_mail_query`, projection and aggregation over the Mail index.** "Top ten senders" or
  "unread per account" is now a `GROUP BY` the server runs, rather than a page of rows pulled into
  the context for the model to tally. It takes the same filters as `apple_mail_search_messages` and
  shares its WHERE-clause builder, so a filter that narrows a listing cannot silently miss the
  aggregate.

  **Aggregation always runs before `limit`, never after.** `limit` caps the number of groups
  returned, and the envelope carries `totalRows` — messages aggregated, never capped — alongside
  `truncated`, so a top-N answer cannot be mistaken for "top N among the page we happened to
  return." That distinction is the whole reason to have the tool: an aggregate computed over a
  truncated page is not a wrong number so much as a confidently wrong one.

  It registers on read-only servers only, for now. Not because it is unsafe with writes on — it
  reaches nothing but the index — but because every tool costs listing tokens on every connect, and
  this one has to prove it saves more than it costs before it goes on the surface most clients see.
  A Code-Mode-style single `execute` tool was considered and rejected first; it relocates the
  tool-surface cost rather than removing it, and collapses per-operation permissioning into one
  opaque call. See [docs/mail-query.md](docs/mail-query.md).

- **The site credits Magenta Creations with the mark**, in the footer, the same form every mgcrea
  site uses. "Unofficial. Not affiliated with Apple" says who this is not, not who made it.

### Changed

- The Microphone row in a surface's Access card now says **"Ask…"** when the button raises the system
  prompt and "Allow…" when it opens the pane, matching the menu-bar popover — it had said "Allow…" in
  both states. Answering the prompt also updates the row now, instead of leaving it reading
  "Microphone needed" until something else triggered a refresh.

### Fixed

- **The Microphone permission could not be granted at all.** 1.9.0 shipped the `sound` surface
  without `com.apple.security.device.audio-input` in the app's entitlements. The app is unsandboxed,
  but the hardened runtime gates resource access too, and without that key macOS does not refuse the
  recording — it refuses to ask: `AVCaptureDevice.requestAccess` returned `false` with no consent
  dialog, and wrote no TCC row. So Cupertino never appeared in Privacy & Security › Microphone, and
  that pane — unlike Full Disk Access, Screen Recording and Accessibility — has no "+" button to add
  it with. The "Allow…" button opened a window with nothing in it to switch on.

  Upgrading is the whole fix. There is no stale grant to clear and no `tccutil reset` to run, because
  the refusal was never recorded.

  `scripts/spike-app-tcc` missed this because it signed its bundle without `--options runtime`; it now
  signs hardened with the app's own entitlements, so a lane that passes describes the app that ships.

## [1.9.0] - 2026-09-01

### Added

- **A tenth surface, `sound`, and the second the app serves in-process.**
  `apple_sound_list_devices`, `get_volume`/`set_volume`, `set_muted`,
  `set_default_device`, `speak`, `recording_status` and `diagnostics` need no grant at all;
  `start_recording`/`stop_recording` sit behind a new `allowRecording` gate that needs the
  Microphone permission.

  **`allowRecording` is independent of `allowWrites`, deliberately.** Volume, routing and speech are
  mutations, but they are not recording, and a caller that wants to set the output device should not
  have to grant the ability to record a room to get it.

  Recordings are written as CAF and never m4a: a truncated m4a is a total loss, where a truncated
  CAF still opens. A recording is exactly the file you do not get a second attempt at.

- **Report an Issue, Send Feedback and Cupertino Support in the Help menu**, matching the rest of
  the fleet. `trackerURL` points at this repository rather than the shared tracker, since Cupertino
  has a public repo of its own, and `preferIssueTracker` orders the tracker above the form to match.
  The site gains the `/support/` page that third link needs — it was the only one with a
  `/feedback/` and no `/support/` — linked from the footer.

- **The site cross-links Bastion as a sibling app**, from one `SIBLING_APP` constant feeding both
  the homepage section and the footer column, so the name, URL and icon cannot drift apart. It
  claims no interoperability: neither repo documents running these servers under Bastion, and a
  cross-promo card is the wrong place to invent one.

### Changed

- **One status verdict per surface, instead of an automation-only glyph.** `StatusModel` and
  `SurfaceStatus` weigh every requirement a manifest entry can declare — Automation, the store
  grant, store readability — into a single health value. The old glyph drew Screen grey with "not
  needed" while every capture refused, and drew Mail green while its store was unreadable.

- **Automation is asked for only when it would be spent.** `Surface` gains `appleEventsScope`
  (`always | writes | nil`): Messages and Contacts script their app only in order to write, so with
  `allowWrites` off they were being polled for a grant they would never use.

- **The JSON-RPC plumbing shared by in-process servers lives in `InProcessRPC`.** Framing,
  envelopes and the blocking-task bridge moved out of `ScreenServer` once a second in-process server
  needed them — extracted rather than copied, which is the drift `surfaces.json` exists to end.

### Fixed

- **The screen capability's icon fallback names an SF Symbol that exists.** It declared `displays`;
  the symbol is `display`, so `NSImage` returned nil and the row would have rendered blank on any
  Mac where `iconPath` had moved. That fallback is mandatory in `surfaces.json` precisely to prevent
  a blank, and a name nobody had checked bought none of it. `make screen-check` now resolves every
  capability's symbol through `NSImage` and confirms its `iconPath` is present — symbol lookup works
  in a bare CLI with no `NSApplication`, so it stays a build gate rather than something only a
  running app would reveal.

- **CI runs the sound surface's gate.** `make sound-check` existed, passed, and was wired into
  nothing — so the second in-process server had the same hole the first one shipped with: a gate
  that only runs when somebody remembers it. It is CI-safe by construction, driving
  `SoundServer.handle` directly and asserting that the gated half stays invisible on a machine with
  no microphone permission, which is exactly what a runner is.

- **README's Surfaces table lists Sound.** The table is hand-maintained prose rather than generated,
  and `make readme-check` — which compares each row's claimed tool count against the registrations
  in the tree — was red on `main`: Sound had shipped with no row at all. It now reads 10 tools,
  counted from the server rather than from the commit message that introduced it.

## [1.8.0] - 2026-09-01

### Added

- **A fifth surface, `screen`, brokering ScreenCaptureKit rather than an Apple app.**
  `apple_screen_list_targets`, `apple_screen_diagnostics` and `apple_screen_capture_surface`, the
  last behind `allowCapture` — off by default, and superseding the one-time-code gates Messages and
  Safari each carried.

  **It has no npm package and could not have one.** The Screen Recording grant lives in the app, so
  the server has to live there too. `surfaces.json` gains a `runtime` field (`node | swift`), the
  generator enforces the `bundleId`/`npmName` rules that each runtime implies, and `ServerHost`
  answers this surface's JSON-RPC directly through `ScreenServer` instead of spawning a node child.
  Everything that loops over surfaces for a reason unrelated to packaging — the bridge, the closed
  table, the settings UI — still takes every surface unchanged; only the lists that actually mean
  "has a node package" read the new `NODE_SURFACES`.

  Identity was measured rather than assumed: an `LSUIElement` Developer ID bundle holds
  `kTCCServiceScreenCapture`, its spawned children inherit it, and the grant survives both
  re-signing and the bundle moving.

- **Settings separates apps from capabilities, and each has a real icon.** `surfaces.json` carries
  an explicit `kind` (`app | capability`) rather than inferring one from a missing `bundleId`. An
  app takes its icon from LaunchServices as before; a capability names its own `iconPath` — Apple's
  own Settings extension, so it sits beside the app icons instead of reading as a different kind of
  row — with a mandatory `symbol` fallback, because Apple's extension names under `/System` are not
  predictable (`DisplaysExt.appex` sits beside `Sound.appex`).

  `screen` is the first capability. The sidebar splits into two titled sections so it no longer
  reads as an app nobody can find in their Applications folder, and the automation caption gains a
  case of its own: "not needed — there is no app to script", rather than the app-only "reads only"
  framing.

- **Claude Code is a drop-in client instead of a copy-a-command one.** The app writes
  `~/.claude.json` directly — top-level `mcpServers` for the client row, `projects[<dir>].mcpServers`
  for local-scope folders — behind a stamp-and-retry guard that refuses a merge computed from bytes
  a concurrent session has since replaced, and a `0600` mode on any file this app creates.

  The previous refusal rested on two claims that do not hold. The file's mode survives the swap;
  and the concurrency risk is the same read-modify-write that `claude mcp add` performs from a
  second process, so handing over the command relocated the race rather than avoiding it — while
  giving up the one advantage this app has, which is that it reads back the file it wrote and can
  report a clobbered entry.

### Fixed

- **The in-process server is gated by something.** The screen surface shipped with no test of any
  kind while every node surface has a suite, and `scripts/verify-servers.sh` structurally cannot
  cover it: it scans a `cli.js` for bare imports and spawns it under the bundled runtime, and a
  surface the app serves itself has neither. `make bundle` runs only that script, so a broken
  in-process server would have reached a signature — which is the exact failure verify-servers.sh
  was written for, after three releases shipped servers that died on their first line.

  `make screen-check` drives `ScreenServer.handle` directly: no socket, no app launch, no licence,
  no TCC grant, so CI runs it as a build gate. It pins the handshake, that a notification draws no
  reply, both states of the capture gate, the closed-table refusals, that the capture schema offers
  no surface without an app, and that an unreadable window list renders as `null` rather than as an
  empty list — absent and EPERM being different findings. Each assertion was checked by
  reintroducing the bug it describes.

  `make smoke-swift` handshakes app-served surfaces through the bridge, and is deliberately **not**
  a build gate: the socket is claimed by bundle identifier, so on any machine with Cupertino
  installed it would test the installed copy and pass while the artifact is broken.

- **"Install and Relaunch" worked, having read as broken.** The relaunch was held until
  `Sessions.live` emptied, but a session is a connection held open for a client's lifetime rather
  than a tool call, so it was rarely empty and the held install never fired. Sparkle's postpone hook
  only fires for an explicit click in the first place — automatic updates are off — so this deferred
  nothing it was meant to. The EOF it was guarding against is still handled unconditionally a few
  milliseconds later, in `updaterWillRelaunchApplication`, which SIGTERMs every server for an
  ordinary shutdown.

- **The Capabilities card no longer fails with an error about a file it does not use.**
  `SurfaceCatalog` spawned a node server through `ServerLocator` for every surface, which for a
  swift-hosted one failed with "dev.json is unusable" — a real error about something with no bearing
  on a server that is not a node process. It drives `ScreenServer.handle` directly for that runtime
  now, so the card still demonstrates the real tool list rather than describing it a second time.

- **The screen surface's detail pane names the permission it actually needs.** Access showed only
  "Automation — not needed" and no Screen Recording row at all, so the surface read as ready while
  every tool would refuse. That row is wired to `Permissions.screenRecording()`, and its button
  opens the settings pane rather than re-calling `CGRequestScreenCaptureAccess`, which only ever
  prompts once. The Store card is hidden for a capability instead of asserting that everything goes
  through Apple Events, and the write-gate caption no longer describes a gate a surface with no
  mutating tools does not have.

- **"Include contents" says what it actually redacts.** The toggle and its caption described only
  the argument half of `CallCapture`'s redaction — a mail body, a message, a note's text — and said
  nothing about the result half, which is withheld entirely on the grounds that every word of it was
  answered by the server. A reader would reasonably have expected return values in the log. It is
  relabelled from "Include message contents", since it governs nine surfaces and the app-wide log
  and "message" fit only two of them, and the caption now names «redacted», the literal string that
  appears.

## [1.7.0] - 2026-09-01

### Added

- **Messages can send a photo, not only text.** `apple_messages_send_message` takes an
  `attachmentId` — the same `attachment.guid` `apple_messages_save_attachment` takes — and forwards
  that file to the conversation. It runs the same source boundary as saving does: the path resolves
  inside `~/Library/Messages` or the send is refused.

  **The two file lanes are gated differently, and that is the whole design.** `attachmentId` reaches
  only files Messages itself already stores, so its blast radius is bounded by construction and it
  ships behind `ALLOW_WRITES` like the rest of sending. Naming an arbitrary local path is a
  different act — an exfiltration primitive, and one this surface is unusually exposed to, because
  the untrusted text that would drive it arrives through this server's own read tools. So `filePath`
  exists as a parameter only when `APPLE_MESSAGES_ALLOW_FILE_SEND` is set, and it is off by default.

  Absent rather than refused: with the flag off, `filePath` is not in the tool's schema at all. A
  parameter that exists and always says no is a parameter a model keeps filling in. There is no
  directory confinement on it, deliberately — any client that can also write files defeats one with
  a single copy, so it would read as a boundary while being a speed bump.

  One call sends one thing, because Messages' `send` takes a file **or** a string. A captioned photo
  is two calls, and a call naming two payloads is refused rather than guessed at.

- **Safari can click, type and scroll on a page — through the extension, with no Apple Event and
  no TCC grant at all.** `apple_safari_page_elements` lists what is clickable with a short id
  apiece; `apple_safari_click`, `apple_safari_fill` and `apple_safari_scroll` act on those ids
  behind the write gate. `page_elements` is ungated: enumerating changes nothing, and it is the
  same class of act as reading a page, which this surface already does.

  **It is the capability `do JavaScript` would have bought, taken through the one door that is
  consented per website.** That verb is still refused for the reasons it always was — global,
  permanent, unscoped, state unreadable. The extension is the same power granted one site at a
  time, visibly, revocably.

  The channel is files in the extension's own container, which is writable as well as readable by
  a same-user process. Nothing else was good enough: `dispatch message to extension`, Safari's
  hidden verb for waking an extension, was measured accepting an empty dictionary and a bogus
  extension identifier without complaint and returning nothing — a message that went nowhere
  cannot be told from one that arrived, which is the same silent failure `do JavaScript` was
  rejected for.

  Two properties the tool descriptions carry because a caller cannot infer them: commands are
  **at-most-once** — a click that times out may still have landed, and must never be retried
  automatically — and element ids **die on navigation**, so a click that loaded something
  invalidates every id the caller holds. Elements are addressed by id rather than CSS selector
  precisely because a stale selector does not fail, it clicks the wrong thing.

  Verified against a fake extension, not against Safari: exercising the real one needs a notarized
  build, since Safari will not list an extension whose container app is not stapled.

- **Notes can attach a file to a note, and reading attachment bytes back actually works.**
  `apple_notes_add_attachment` puts a file into a note — the only way to get an image in there,
  since an `<img>` in the body is dropped. It goes through the Standard Suite's
  `make new attachment ... withData:`, licensed by note's hidden `<element type="attachment">`
  even though every property on the attachment class itself reads `access="r"`.

  **`save_attachment`'s file lane had never saved a single real attachment.** It resolved against
  the attachment id, but `ICAttachment` carries no path of its own and the id Apple Events hands
  back contains slashes, so no directory was ever named after it. Its tests passed because the
  fixture used a shape the dictionary does not return — the failure was invisible from inside the
  suite. The bytes live behind `ZMEDIA`, a foreign key to the `ICMedia` row holding the identifier,
  generation and filename segments, and `#findMedia` resolves through that row now, established
  against a live store by `scripts/probe-notes-media.mjs`.

  It also corrects a claim these docs had been making: attachment bytes were called the one pure
  capability gain of the file lane. They are not. Notes answers `save attachment ... in <file>`
  itself, over Apple Events, with no Full Disk Access at all — the file lane buys speed here, not
  capability.

- **Every server publishes to the MCP Registry.** Each surface ships a `server.json`, and a
  `publish-registry` job pushes it once the npm publish for that tag has landed. A client that does
  not already know these packages exist finds them through the registry, which is also what feeds
  the third-party directories; `docs/alternatives.md` records why that was worth automating, which
  is that every rival is listed in several and this was listed in none.

  **It runs after `publish-npm`, never beside it.** The registry proves ownership by fetching the
  just-published tarball's `package.json` from registry.npmjs.org and checking its `mcpName`
  against `server.json`'s `name`, so a job running in parallel races the very publish it is
  validating and fails on a version npm has not seen yet. Authentication is GitHub OIDC against the
  `io.github.mgcrea/*` namespace, so there is no registry token to store, rotate, or leak from a
  laptop. A tag whose package has no `server.json` — `core`, `app`, `api` — is resolved and
  skipped rather than failed, and a version already in the registry is a notice rather than a red
  run over a release that already completed.

  `scripts/generate-version.mjs` owns both version fields in each `server.json`, so what the
  registry receives agrees with the tag by construction rather than by a second bump somebody has
  to remember.

### Fixed

- **The Safari extension's manifest version tracks the app again.** `manifest.json` said `1.0`
  while the appex around it correctly said 1.6.0 — the bundle version comes from
  `MARKETING_VERSION` at build time, so Safari and `pluginkit` always showed the right number and
  nothing ever surfaced the stale one. `scripts/generate-version.mjs` owns the field now, so
  `make version-check` fails on drift like it does for every other copy of the version. MV3 allows
  only one to four dot-separated integers, so a pre-release suffix is dropped rather than copied.

  It was not cosmetic. The extension now stamps `extensionVersion` on every capture and result,
  and the server uses it to name the one cause of silence a caller cannot diagnose: a Sparkle
  update swaps the appex immediately, but an already-open tab keeps running the previous content
  script, orphaned and unable to answer. That is indistinguishable from "not allowed on this site"
  and has a completely different fix, so the timeout now says to reload the tab — but only when a
  capture stamped with another version proves it, never on a guess.

  **`page_elements` never hands out a credential.** It reports what a text field holds, and
  `input[type=password]` is a text field — the first cut of it returned passwords and card numbers,
  from a tool marked read-only whose description did not mention values at all. A field classified
  as a credential now comes back `redacted: "credential"` with `hasValue` and no value, and no
  setting returns it. The classification runs in the content script rather than the server, because
  a result crosses the boundary as a file in the appex container: redacting afterwards would mean
  writing the secret down first.

- **Safari can read a one-time 2FA code, behind `APPLE_SAFARI_ALLOW_CODES`.** Off by default, its
  own gate rather than the write gate — reaching a read through `allowWrites` would mean granting
  the right to click a button in order to see a number.

  A code on a page is in one of two places and they need different mechanisms. In a FIELD, where
  AutoFill put it: `page_elements` returns its value under this flag. Rendered as TEXT, which is
  the ordinary case: `apple_safari_find_codes` scans the live DOM, because there is no input to
  enumerate and `read_page` cannot help either — a code delivered by XHR into an already-open tab
  was never captured.

  The page returns bounded excerpts and judges nothing; extraction runs on the server, on the same
  heuristic Messages uses. That heuristic moved to `@mgcrea/mcp-apple-core` when Safari became its
  second caller, rather than being duplicated into a second copy that would drift. It is the first
  heuristic in core, which has otherwise been plumbing, and it is **reused rather than
  re-validated**: its test table is SMS-shaped, and a web page is a much richer source of digit
  runs. `low` confidence cannot occur on this lane at all — the only route to it is a shortcode
  sender, and a page has none — so a digit run with no keyword near it yields nothing.

  **There is no `ageSeconds` here and there cannot be.** A message carries the time it arrived; a
  paragraph does not, and an expired code reads exactly like a live one. `pageAgeSeconds` bounds
  the age from above and never from below.

  `apple_safari_fill` stopped forbidding it, which it had done since before any of this existed —
  its description told a caller to never put a one-time code through it, so the two halves of this
  feature contradicted each other and the read was useless. Filling a code is now the case it names
  first. A password or a card number is still not: nothing here can read either, so a value about to
  go through that tool came from somewhere else. It also now says what it cannot do — a site that
  splits a code across six single-character boxes takes one string into one element and will not
  work, so enumerate again and check rather than assuming it took.

  It reads a code a **website shows**. It does not reach Passwords.app, whose four lanes are all
  closed and stay closed — `docs/passwords.md` now carries a table of the four questions so the two
  do not get conflated, and records the extension as a fifth lane it had not evaluated.

- **A tool's `limit` can no longer quietly exceed the ceiling its own description advertises.**
  Twenty-odd call sites spelled `limit ?? maxResults` by hand in five different ways, and three
  surfaces did it with no `Math.min` at all — so their real ceiling was `maxResults` while
  `limitArg`'s description told the model the default was 25. A model that trusted the description
  and omitted the argument could get eight times the rows it asked for. `resolveLimit(limit,
maxResults, fallback)` in `@mgcrea/mcp-apple-core` replaces every one of those spellings across
  all eight surfaces, and is now the only place a caller's limit meets the configured ceiling.

- **`apple_safari_read_page` bounds what it returns.** `maxChars` was optional with no fallback, so
  a call that omitted it got the whole capture — up to the extension's own caps of 256 KiB of text
  or 1 MiB of html, a quarter of a million tokens out of a tool a model reaches for casually. It
  defaults to 32,768 characters now, the same call `get_message_source` already made for its own
  byte budget.

- **`apple_messages_list_messages` honours `defaultRangeDays` when it is given only a `from`.**
  `client.window` was called with the parsed `from`/`to` and nothing else, so naming just a start
  ran all the way to now, however far back that start was. The setting has been in the config since
  this surface shipped, with a comment describing exactly this behaviour, and nothing ever read it —
  Safari already closed an open-ended range this way and Messages did not. `find_codes` keeps its
  own open-ended call, where "until now" is genuinely what is meant.

- **The Safari extension's toolbar icon renders as a disc rather than a squircle**, which is the
  shape Safari actually masks a toolbar item to.

### Changed

- **Updates is its own pane in Settings, instead of a section partway down General.** It was
  under the version number on the theory that somebody wondering whether they are current has
  already looked there, which holds only for people who scroll. Automatic checking is off until
  asked for, so Check Now is the only way an unopted build ever looks at all, and it was the
  second card on a page otherwise about launching at login and where the bundle lives. The pane
  repeats the version in its first row, so "am I current" is still answered in one place.

- **Mail's message rows carry `ref` alone, not `ref` plus the three fields it is built from.**
  `id`, `accountUuid` and `mailbox` are exactly what a `MessageIdentity` is assembled out of — it
  names them now — so repeating them on every row of every list paid for the same identity twice,
  measured at 38% of a 25-row reply. Both call sites still carry them internally and drop them once
  `ref` exists. A caller that was reading those fields off a row should read them off `ref`, which
  is the value every tool taking a message already wants.

- **Tool results are compact JSON.** Every result went through `null, 2` pretty-printing; measured
  against these servers' own response shapes that added 25-41% to the payload depending on how many
  short keys a row carries, worst on exactly the lists already big enough to matter. A model has no
  use for the indentation.

## [1.6.0] - 2026-08-31

### Added

- **The Activity log can be kept, not just watched.** Settings ▸ Activity turns on a durable log:
  append-only files under Application Support, readable only by you, with retention by age and by
  size. Off by default, and with it off nothing about the app changes — the log stays a ring in
  memory that is cleared when Cupertino quits.

  **Message contents take three separate switches to reach disk.** One to record them at all, one
  to keep a log, and one more to let contents into the file, with a warning on the last. A mail
  body, a message and a note's text all arrive as tool arguments, so "record arguments" and "write
  my mail to a file" are two different decisions and are asked as two different questions.

  **Each record carries a hash of the one before it**, so an edited field, a removed record or a
  truncated file can be detected — and the pane says exactly that much. It catches tampering by
  something that does not know it is a chain. It is not proof against anyone who can write the
  file, because they can recompute it, and claiming otherwise would be the kind of security
  sentence nobody can check. Retention drops whole files at a time for the same reason: a chain
  cannot lose a record from the middle and still verify.

- **The log can be exported, and signed if you want it.** Export writes the log alongside a
  manifest naming each file, its record count and its digest. The count is the part that matters:
  a chain cannot detect its own truncation, because cutting off the end leaves a shorter chain
  that still verifies.

  Signing is optional and off unless asked for. It proves an export came from this Mac and was not
  altered afterwards; it does not prove the log was not curated before it was signed, and it means
  nothing to someone who has not been given the key some other way — so the pane shows a
  fingerprint to send them once. A new Mac makes a new key, and exports already signed keep
  verifying against the old one.

- **The Activity log has a search.** It matches the tool name, the surface and the arguments and
  results a call carried, so "which call touched that note" is answerable without reading the
  feed. A row whose match falls past the truncated preview opens itself, rather than appearing in
  the results with no visible reason for being there.

- **Logs and Settings are one click from the menu bar.** Two glyphs beside Quit, with ⌘L and ⌘,
  while the panel is open. The log is the destination the panel argues for: every line in it is a
  count of calls, and "what were those calls" is the question the summary raises and cannot
  answer.

- **Safari can open a page and save one for later.** `apple_safari_open_url` opens a URL in a new
  tab or in the tab the user is looking at, and `apple_safari_add_reading_list_item` saves one to
  the Reading List. Both are Apple Events behind `APPLE_SAFARI_ALLOW_WRITES`, so Safari is the
  first surface whose write lane needs no Full Disk Access at all — and the last surface that had
  no write lane. `supportsWrites` in `surfaces.json` flips with them.

  The reason it was false gets a correction rather than a reversal. It read "opening a URL or
  adding to the Reading List is an Apple Event that navigates a real, visible browser", which is
  true of the first and false of the second: `add reading list item` opens nothing and loads
  nothing. That is why it was the verb to build first.

  **No `do JavaScript`, and a navigation verb is where that decision gets tested.** Navigating a
  tab to a `javascript:` URL is that verb through the front door — same capability, without the
  developer-menu toggle, through a tool whose description says it opens web pages. Measured on
  macOS 26.6: Safari **accepts** such a URL, with no refusal and no toggle involved, so this is
  the boundary rather than a precaution. Both writes take an http/https allowlist, enforced before
  any Apple Event is sent and again inside the JXA, and `test/writes.test.ts` asserts a refusal
  dispatches nothing at all. Clicking and filling belong to the extension lane, where Safari
  grants one website at a time; they are not built.

  Three disclosures the caller cannot infer, all carried in the tool output or its description:
  these verbs LAUNCH Safari when it is not running; a Reading List add FETCHES the page in the
  background, so saving a link contacts that host from the user's browser; and an add is
  `verified: true` or `null`, never `false` — Safari writes `Bookmarks.plist` on its own
  schedule, so an add that worked is routinely invisible a moment later, and a caller that read
  that as failure would retry into a duplicate that no verb can remove.

  The JXA was written from the dictionary and measured afterwards, which is the reverse of how
  every other lane here landed — `scripts/probe-safari-write.mjs` is the instrument, and it found
  the uncertain idiom sound: `tab-push` in 166 ms, `current-tab` in 108 ms, the Reading List add
  in 148 ms, and the `open location` fallback never fired. It also found the shipped tool
  advertising a `title` parameter Safari overrules: a custom title survives only for a URL that
  does not resolve, which is both why the description now calls it best-effort and how the
  background fetch was discovered. Safari commits an add to `Bookmarks.plist` after a measured 2 s,
  which is why the confirmation is two looks a beat apart rather than the immediate re-read it
  started as — that one could never have found anything.

### Changed

- **The Safari pane reports the extension.** Safari is the only surface with three independent
  lanes, and its pane rendered two of them: Access is the Apple Events lane, Store is the file
  lane, and the extension — the only route to page content, and the only thing
  `apple_safari_read_page` runs on — was not shown at all. A Page content card now sits between
  Store and Capabilities, saying whether the extension is enabled, how many pages it has captured
  and how fresh the newest one is, with the two setup steps behind a disclosure.

  It belongs in the app because it cannot live anywhere else: a disabled extension leaves its last
  captures on disk and stops adding more, so `apple_safari_diagnostics` goes on reporting a healthy
  store that answers with an ever-older page. Only Safari knows the switch is off, and only the
  containing app may ask it. The count is what makes the row worth more than the switch — Safari
  grants the extension one website at a time, so "enabled" and "allowed nowhere" look identical
  until something counts the captures. Verified against the running extension: 4 captures and a
  261-second newest age, the same two numbers `apple_safari_diagnostics` reported off the same
  directory.

### Fixed

- **A composer shrunk to hide the citation-stripping flash stayed shrunk.** Mail persists the
  compose window's frame, so the [1, 1] window pushed off-screen while quotes were stripped was
  inherited by the next composer opened by hand — and on a send that only saves a draft, that was
  the very window the caller had just been told to review in Mail. The frame is read before the
  window moves (once off-screen the window server answers with what it clamped to, not what you
  chose) and restored, position first, before the caller sees the window again — on the failure
  path too, so a strip that throws does not cost you your composer. A window whose geometry cannot
  be read back is left alone rather than hidden with no way to put it back.

- **The Safari extension row no longer offers a button that cannot work.** It showed "Open Safari…"
  for every state that was not enabled, including `notInstalled` — which is the normal answer on a
  locally built app, where the appex is stripped because Safari will not list an extension whose
  container is not notarized. The button is now absent in the two states nothing in Safari can
  resolve, the same way the Automation row stopped offering "Allow…" for states that cannot be
  re-prompted.

- **"Open Safari…" opens Safari's Extensions settings**, with Cupertino selected, rather than
  launching the browser and leaving someone to find a three-level menu. There is still no
  `x-apple.systempreferences:` pane for it, which is why this was a plain launch; there is a
  `SFSafariApplication` call that does exactly this, and the launch is kept as its fallback.

- **The extension's state was only read when a window opened.** It is the one status here that
  someone changes in another app and comes straight back to check, and it is re-read on every visit
  to the Safari pane now.

- **A Safari error that was not "no such extension" reported as "not installed".** `SFErrorCode` has
  three values and only the first means that; the other two are "we could not ask", which is a
  state the enum already had. Reporting them as a missing extension is the one answer that sends
  someone to reinstall the app.

- **`notInstalled` claimed a cause that was only true of a local build.** It said "not in this build
  — a locally built app ships no extension" to everyone. In a release build the likely cause is
  different and so is the fix: Safari will not list an extension whose container is translocated or
  outside `/Applications`, which `InstallLocation` already knew and no row was asking it.

## [1.5.0] - 2026-08-31

### Added

- **Safari can read what a page actually says.** `apple_safari_read_page` returns a tab's readable
  text or its raw HTML — the capability this surface has never had and the one most often expected
  of it. It arrives through a Safari web extension rather than Apple Events, so it needs no Full
  Disk Access and no Automation grant. Verified end to end against a real capture rather than only
  in tests: Hacker News, 3,681 characters of text, through the built server over stdio, on a run
  that reported `history=UNREADABLE` in the same breath. The three Safari lanes are independent,
  and this is the one that needs no grant at all.

  macOS does offer a built-in route — "Allow JavaScript from Apple Events" — and it is a skeleton
  key: one switch, no scope, and afterwards any process that can send Apple Events runs script in
  any tab, including whatever is logged in. Its state cannot even be read back, so nothing can tell
  you it is on. The extension is asked per website instead.

  The hand-off is a file, because nothing can push into a running MCP server: `ServerHost` spawns
  node with a fixed environment and there is no channel afterwards. The extension writes captures
  into its own appex container, which is 0700, owned by the user and not TCC-protected, so the
  unsandboxed server reads it with no grant and no app group — measured with a negative control, a
  shell denied on `History.db`, `~/Library/Mail` and `chat.db` still reads three appex containers.
  It is a cache and says so: a 30 minute TTL, 20 entries, 256 KB of text.

  Settings grows a row under Page content saying whether the extension is switched on, with a
  button into Safari, where that switch actually lives — there is no system preferences pane for
  it. Only the containing app can ask: a standalone binary calling the same API is refused with
  `SFErrorDomain` error 1. A disabled extension leaves its last captures on disk and simply stops
  adding more, so without this the store keeps looking healthy while answering with an ever-older
  page.

- **The Activity log records what a call was made with, not just its name.** A per-surface capture
  mode chooses between names only, arguments, and arguments with results. Content is blanked by
  default, and separately: a mail body, a message and a note's text all arrive as arguments, so the
  prose inside them is dropped while the structure — which tool, which mailbox, which recipient —
  is kept. Nothing is written to disk; the log stays a bounded in-memory ring.

- **Messages can read one-time codes**, behind `APPLE_MESSAGES_ALLOW_CODES`. `find_codes` is a
  read, and the reason it needs a switch of its own rather than riding on `allowWrites` is what it
  completes: this server already holds the conversation history while a sibling holds Mail, which
  between them is the password-reset channel. Adding live authentication codes to that assembles an
  account-takeover primitive out of parts that were each individually reasonable, so it defaults
  off. It ships in place of a Passwords surface, which does not exist.

- **Safari tells the frontmost tab from the merely active one.** `active` is selected in its own
  window, so two open windows produced two active tabs and nothing said which one a person was
  actually looking at. `apple_safari_list_tabs` now also reads Safari's own `frontmost` property
  and each window's front-to-back index, marks at most one tab `frontmost`, and takes
  `only: "active" | "frontmost"` to narrow the result. When that order cannot be read it says
  `windowOrderUnknown`, so a caller asking for it gets an explanation rather than a silent empty
  list.

  The history enrichment behind it was rebuilt at the same time. Safari shares no id between the
  live-tab and history lanes, so the join is a URL and nothing else, and the old one was a single
  exact lookup plus a query-stripping retry run as up to 2N individual reads. An ordered ladder now
  tries fragment, trailing slash, scheme, `www.` and tracking parameters before falling back to
  that query strip as the weakest rung, resolves a whole tab set in one chunked SQL `IN`, and
  reports which rung answered so a caller can tell a faithful match from a loose one.

- **Surfaces can be switched off, in Settings › Surfaces.** A surface that is off is not served at
  all: it is left out of the server keys Cupertino writes into a client's config, pruned from the
  configs it has already written, and refused at the bridge if an older config still asks for it.

  The cost this removes is the one `ProjectScope` already measured — eight servers wired into every
  client means every session carries tool definitions for surfaces nobody uses. Turning one off is
  how you stop paying for the ones you do not want, without giving up the ones you do.

  Switching a surface off also stops its running servers with `SIGTERM`. An MCP host opens one
  stdio connection when the editor launches and keeps it for the life of that editor, so refusing
  new connections alone would have left the tools sitting in a session that outlived the decision.

  Clients configured before the change keep the entry until you press Update, and the Clients pane
  now says which ones still hold it. Claude Code and Codex get a copyable removal command; Visual
  Studio Code has no command that removes a server, so that row explains the manual edit instead.

  Absence means enabled, so nothing changes for an existing install and a surface added in a later
  version still arrives switched on.

### Changed

- **Every per-surface control now lives in the main window, and Settings keeps only what has no
  surface.** Automation and the write toggles left the Permissions pane for the surface detail
  pane, which already carried both. Permissions is now Full Disk Access, Accessibility and System
  Events — the three grants that cannot be expressed per app.

  The main window has had one pane per surface for a while, and that pane's own note records these
  facts having once been "scattered between the popover, the Permissions tab and the log filter"
  with nothing answering "is Mail working" in one place. A second copy in Settings was that
  scattering, still going.

- The sidebar dims a switched-off surface rather than hiding it, and drops its automation glyph — a
  TCC grant reported against a server that will never start is a true fact about the wrong subject.
  Right-clicking a row turns it off without leaving the list. The detail pane replaces Access and
  Capabilities with a single card saying what is off; Capabilities in particular no longer spawns
  the server, which is the one thing a switched-off surface must not do.

- **Screenshot runs no longer resize the developer's own windows.** `HostedWindow` named a frame
  autosave even under screenshot mode, so every `make screenshots` wrote the capture's pinned size
  back into `UserDefaults` under the key the real window reads. Found as a Settings window
  remembered at 1000x772 against a main window at 1120x572 — `DemoSeed`'s two pinned sizes plus a
  titlebar, exactly — which is a Settings window 200pt taller than the one it opens in front of.

  Closing that leak exposed what it had been hiding: the main window passed no `contentSize` at
  all, and its captures had been relying on the leaked frame to come out at 1120x540 rather than
  SwiftUI's 780x492 fitting size. It now pins its own, the way the Settings window already did.

  Both windows also set `tabbingMode = .disallowed`. Neither is a document, and on a Mac set to
  "Prefer tabs when opening documents: Always" macOS was free to absorb Settings as a tab of the
  main window.

- The Settings window opens a little smaller, at 720x520, so the main window's sidebar stays visible
  behind it.

- The two Settings App Store plates were re-aimed. `settings` now photographs the Clients pane,
  which nothing showed before; `writes` is the main window on a surface with writes off, where the
  capabilities card reports seven tools against Mail's twenty. The write gate used to be pictured
  as a row of toggles, which showed the control — this shows the consequence, and the numbers come
  off the real server rather than a fixture.

- **The menu bar glyph is a setting sun**: a solid disc clipped by a stroked horizon, replacing the
  thin-wave mark it had before. The cut is a `clipPath` rather than the canvas's own mask —
  measured through `NSImage`'s SVG rep, the mask's soft edge leaves about 25% residual alpha along
  the cut and bridges the disc and the horizon into one shape. The connected state adds a halo
  whose gap was swept rather than chosen: 2.4 units is one step past where the ring's antialiased
  edge stops fusing with the disc at 2x.

- **The website gained a Safari section, a privacy policy, a feedback form, and the EULA at
  `/terms`.** The Safari section is about the permission rather than the feature, which is the same
  argument the rest of the site already makes about Full Disk Access and terminals: reading a web
  page is unremarkable, and what you hand over in order to do it is not. The EULA is rendered from
  `apps/apple/EULA` rather than restated, so the document a buyer agrees to at checkout is the one
  the app was built with. The feedback form exists for the reports that should not be public — a
  useful Cupertino bug report quotes a subject line, a chat, an account name or a contact, and the
  issue tracker is public and permanent. Organization and WebSite JSON-LD were added alongside.

- The menu bar popover groups its buttons by what they do: "Open Cupertino" sits left, and
  "Settings…" moves right to join "Quit". What opens something is on one side, what leaves is on
  the other, and Settings belongs with the second — it is a window you go to, not a thing the
  panel itself does.

### Fixed

- **The Activity log pane rendered nothing at all.** Its footer caption grew a second sentence when
  arguments started being recorded, and it carried `fixedSize(horizontal: false, vertical: true)` —
  a request for whatever height the text needs at the width it is proposed. Inside that `HStack` the
  proposed width is near zero, so the caption wrapped into a column 2060pt tall, the split view
  adopted that as its ideal height, and a 572pt window laid its entire contents out at y = -587.
  Sidebar, log and footer all existed in the accessibility tree and none of them was on screen.

  The ask is now bounded with `lineLimit(3)` instead — three, not the two the capture needs, because
  this window goes down to 780pt wide and truncating a privacy claim with an ellipsis is the one
  way this footer must not fail. `layoutPriority` and a flexible `frame` were
  both tried and neither reaches it — the fix is not to ask for an unbounded height in the first
  place. It was latent under the one-line caption, which wrapped tall enough to be wrong and short
  enough to fit.

  Found by the screenshot pipeline: the `activity` and `prompt` plates came out as empty windows,
  and because both were empty they were also byte-identical, which `appshot check`'s duplicate
  detection reports as a staging failure rather than a visual change.

- **Settings no longer opens as a tab of the main window.** `NSWindow.tabbingMode` defaults to
  `.automatic`, so on a Mac with Desktop & Dock → "Prefer tabs when opening documents" set to
  Always, macOS tabs any two same-class titled, resizable windows together. Neither of this app's
  windows is a document and neither has a second instance to be tabbed with, so Settings was
  absorbed as a tab of the main window and ⌘, appeared to do nothing — the pane it opened was
  behind the tab already showing.

- **Maps is no longer described as read-only.** The Permissions pane derived its Automation caption
  from `usesAppleEvents` alone, where false meant "not needed — this surface reads only". That held
  for every surface until Maps, which is the only one with `usesAppleEvents` false that writes
  anyway, through SQL into its Core Data store rather than an Apple Event. So the one surface that
  reached the false branch was the one the sentence was wrong about, and 1.4.0 shipped it next to a
  working write toggle. It branches on `supportsWrites` now; the grant is equally not needed either
  way, and only the reason differs.

- **A green Accessibility row that was not actually working.** This shipped in the 1.4.0 build and
  is recorded here because it was never announced. One bundle identifier can hold several
  Accessibility entries at once — one per path and signature it has been granted at, so an
  installed copy, a debug build and every earlier reinstall each get their own — and the app's
  `AXIsProcessTrusted()` check and the servers' functional check can match different ones. `tccutil
reset` reported clearing four entries for `io.mgcrea.cupertino` on the machine that surfaced it.
  The cure is clearing them and granting once from the running bundle, then never granting again.
  Diagnostics, the Settings hint and the code comments now say that instead of the retracted claim
  that Accessibility simply does not inherit.

## [1.4.0] - 2026-08-30

### Added

- **Maps can write, and does it without an Apple Event.** `apple_maps_add_favorite` and
  `apple_maps_remove_favorite` ship behind `APPLE_MAPS_ALLOW_WRITES`, making Maps the first
  surface here whose writes send no Apple Event at all — `usesAppleEvents` stays false.

  Maps has no scripting dictionary and no App Intents registered on macOS, so the write is
  SQL into its Core Data store. The one thing that cannot be synthesised is the GEO place
  record, so it is never synthesised: the place is opened through the `maps://` URL scheme,
  Maps mints the record into Recents, and it is copied. The insert needs three tables — not
  the eight the app touches — and Core Data mirrors it to iCloud by itself, confirmed on a
  second device.

  Two costs the tools state rather than hide: adding a place the store does not know leaves
  an entry in the user's Recents, and because the store is CloudKit-mirrored the write
  reaches every device on the account. There is no local-only insert here.

- **`apple_maps_list_unfiled_places` reaches the saved places that are in no Guide.**
  Resolving collection membership exposed a gap it could not close: 30 collection items,
  18 filed in a Guide, 12 in none — and no tool could list the 12.
  `apple_maps_list_collections` reported the 18 and said nothing about the rest, so the
  counts simply did not add up.

  They are not debris. `Z_PRIMARYKEY.Z_MAX` equals the live count for both `Collection`
  (10) and `CollectionItem` (30), so Core Data has never deleted either — the leftovers
  theory is disproved by the store. Correlated against the rest of it, **7 of the 12 exist
  nowhere else**: not a favourite, not in another Guide, not in recents. Those were
  reachable only by guessing a search term. `apple_maps_list_collections` now also carries
  an `unfiled` count so the shortfall is visible rather than silent.

  The filter guards its subquery — `NOT IN` is false for EVERY row once the subquery
  yields a single NULL, so an unguarded version reports "no unfiled places" whatever the
  store holds. A test inserts a NULL join row and fails without the guard.

- **Maps can list the places in a Guide.** Collection membership turned out to be
  `Z_6PLACES(Z_6COLLECTIONS, Z_7PLACES)`, a Core Data MANY-TO-MANY join table —
  `Z_PRIMARYKEY` decodes ordinal 6 as `Collection` and 7 as `CollectionItem`. Because a
  many-to-many leaves no column on either entity, the four names guessed from Core Data
  convention (`ZCOLLECTION`, `ZCOLLECTION1`, `ZPARENTCOLLECTION`, `ZOWNINGCOLLECTION`)
  could not have contained the answer, and `apple_maps_list_collection_places` returned
  nothing for every one of the 10 Guides.

  The key is now DISCOVERED BY RUNNING THE JOIN and scored against `ZPLACESCOUNT`, Maps'
  own count per Guide, accepting only a candidate that reproduces all ten numbers exactly.
  That bar is the point: `ZCOLLECTIONITEM.ZMAPITEM` joins `ZCOLLECTION` for 3 of 10
  collections purely because map-item and collection row ids are both small integers, so a
  resolver picking the best-covered joinable column — the rule this file already uses for
  coordinates — would have filed places under the wrong Guides and looked like it worked.
  Scoring also survives Apple renaming the relationship, which a hard-coded `Z_6PLACES`
  would not.

  Membership being many-to-many, one place can sit in several Guides, so the query asks
  `IN (SELECT ...)` rather than joining. 30 item rows, 18 of them in a Guide; the other 12
  belong to no collection at all.

  Apple's own schema says so, which is the confirmation: Core Data maintains
  `ZPLACESCOUNT` with a trigger that counts `Z_6PLACES.Z_6COLLECTIONS`. The oracle is
  therefore DERIVED from the mechanism, so an exact match is guaranteed for the real
  relationship and coincidental for everything else.

  `scripts/probe-maps.mjs` never asked the question — it enumerated columns but not `Z_*`
  tables, so the join table was invisible to it. It now scores every mechanism against
  `ZPLACESCOUNT` and prints the winner. The offline fixture was the second reason this
  survived: it was HAND-WRITTEN and declared a `ZCOLLECTION` column the real store does not
  have, so the suite proved membership worked against a column that never existed — the
  same shape as the `ZMUID` overflow below, a comfortable fixture passing while the real
  store failed. It is now captured by `pnpm probe:maps --write`, and recapturing it turned
  24 green tests red — every one of them a test that had been proving something about a
  schema Apple does not ship.

- **Captured fixtures no longer carry Core Data's triggers.** `writeFixture` omits them.
  Maps' store has eight that maintain derived columns by calling
  `NSCoreDataDATriggerUpdatedAffectedObjectValue`, a private function that exists only
  inside Core Data, so replaying them into `node:sqlite` made every INSERT into a
  triggered table fail with "no such function" — 18 tests at once, none of whose messages
  named the cause. A fixture replays SHAPE; the behaviour those triggers implement is Core
  Data's, not the store's. The header records how many were dropped, and the fingerprint
  still counts every object.

- **Maps refs are now stable across an iCloud re-sync.** `ZIDENTIFIER`, a Core Data UUID, is
  set and distinct on every favourite, collection, collection item and recent on a real
  store, so refs carry it instead of the Core Data row id and survive the renumbering a
  re-sync causes. A store without it falls back to row ids and keeps the old
  session-scoped caveat. The column is adopted only when it is populated AND distinct on
  every row — a partially populated one would give durable refs for newly saved places and
  fail silently for everything already there.

  It was found by DIFFING THE STORE WHILE MAPS SAVED A PLACE, not by reading the schema.
  `pnpm probe:maps` never reported it, because a probe can only report columns somebody
  thought to look for.

### Changed

- **The read-only verdict was retracted, and the measurement that produced it kept.**
  `pnpm probe:maps-write` ([scripts/probe-maps-write.mjs](scripts/probe-maps-write.mjs))
  snapshots the store, waits for a place to be saved by hand, and diffs. Saving one place
  moves eight tables and bumps ten `Z_MAX` counters, including a ~1.2 KB GEO protobuf and
  two ~3 KB encoded `CKRecord`s, plus the `NSPersistentHistoryTracking` rows the CloudKit
  exporter reads to decide what to upload. `mapssyncd` holds the store open even with Maps
  quit, so there is no quiet moment either.

  That measurement is what closed the lane, and closing it was the wrong inference: it
  recorded **what Maps does**, and a write only has to do **what Maps requires**. Three of
  those eight tables are all it takes, once the GEO record is minted by Maps itself through
  the `maps://` URL scheme rather than synthesised. Reading the first number as the second
  is the mistake, and it was made three times before it was caught.

  The App Intents lane was checked too and stays closed: Maps ships strings for `Add Places
to List` and `Remove Places From List`, but the actions are not registered in Shortcuts on
  macOS 26.6 — Maps is a Catalyst app carrying the iOS resource bundle, so the strings ship
  regardless. The Accessibility lane is open and simply unbuilt: with a place card open Maps
  exposes named, pressable `Favorite` and `Add` controls, 219 of its 236 pressable elements
  carry names, and the grants inherit into the app's servers. All four lanes are recorded in
  [docs/maps.md](docs/maps.md) with what would have to change for each answer to flip.

### Fixed

- **The social card said "8 Apple apps".** `SPELLED` in
  [apps/website/src/config.ts](apps/website/src/config.ts) ran out at "seven" the day Maps
  shipped, and its fallback is `String(length)` — so the one heading rendered into
  `og-image.png` used the exact spec-sheet digit that array exists to prevent. Nothing in CI
  reads a picture, so it was invisible to every gate. The list is padded past the current
  count on purpose: one that ends at today's number fails silently again on the ninth
  surface.

## [1.3.1] - 2026-08-27

### Added

- **Maps is the eighth surface, and the first that cannot send an Apple Event.**
  `@mgcrea/mcp-apple-maps` reads the places saved on this Mac — favourites, collections (Guides)
  and recents — with real coordinates and addresses, through `apple_maps_list_favorites`,
  `apple_maps_list_collections`, `apple_maps_list_collection_places`, `apple_maps_list_recents`,
  `apple_maps_search_places`, `apple_maps_get_place` and `apple_maps_diagnostics`. Configuration is
  `APPLE_MAPS_STORE`, `APPLE_MAPS_INDEX_MODE`, `APPLE_MAPS_MAX_RESULTS` and
  `APPLE_MAPS_EXPOSE_PROMPTS`.

  Maps ships no scripting dictionary, so `usesAppleEvents` is FALSE for the first time in
  `surfaces.json` — which means adding this surface did **not** widen the Apple Events consent
  string the app asks for. It also means there is no second lane: without Full Disk Access this
  server returns an error rather than an empty list, because an empty list of favourites reads
  exactly like a person who has saved none.

  Read-only, and for a firmer reason than Safari's. The store is mirrored to iCloud by
  `NSPersistentCloudKitContainer`: a write is an edit to one replica of a synchronising object
  graph, underneath a running app that is also editing it, with `NSCK*` bookkeeping tables a
  third-party writer would not maintain. `APPLE_MAPS_ALLOW_WRITES` is accepted and ignored, and
  `tools.test.ts` asserts the tool list is identical with it on and off.

  Two bugs were caught only by running against a real store, and both are the kind a comfortable
  fixture cannot reach. `ZMUID` is a 64-bit Apple place id — a real one reads
  `-2679868148951248105` — and `node:sqlite` THROWS past `Number.MAX_SAFE_INTEGER` rather than
  truncating, so reading it as a number failed the entire favourites listing rather than that one
  field; it is now `CAST(... AS TEXT)`, which is the rule `docs/surfaces.md` already stated. And 12
  of 20 linked favourites carry `ZMUID = 0`, a sentinel rather than an id, now reported as null so
  two unrelated places cannot be taken for the same place.

  Columns are resolved by COVERAGE rather than by name, which no other surface has needed:
  `ZHISTORYITEM` carries both `ZLATITUDE` (1 row of 33) and `ZLATITUDE1` (19 of 33), and taking the
  first recognised name would report that Maps holds almost no coordinates.

- **`pnpm probe:maps`, and two spikes recording how this surface was nearly lost.**
  `scripts/probe-maps.mjs` reports the entity shapes, resolves the id bridge by running the join
  rather than reading column names, and detects the date epoch. `scripts/spike-maps-store.mjs`
  answers "is there a store behind the grant at all", and refuses to report a negative unless it can
  first open four stores that shipped surfaces read daily — Maps was declared "no file lane" three
  times by processes that never checked they could see anything. `scripts/spike-maps-ax.mjs` is the
  record of the Accessibility lane that was measured and rejected: readable, but ~14 s per read with
  no coordinates and no stable identifier, against 0 ms and both from the file lane.

### Fixed

- **`looksLikeDateColumn` never matched a single Core Data column.** Its token boundary was `_`,
  written for snake_case schemas like Calendar's `start_date`; Core Data has no underscores, so
  `ZCREATETIME` and `ZLASTVISITEDDATE` silently returned false in every Notes, Contacts and Maps
  store. A date detector that quietly finds nothing is exactly what `docs/surfaces.md` means by
  "dates are the richest source of silent errors". The new rule matches on SUFFIX rather than
  substring, because substring matching recreates the `calENDar_id` trap in a new alphabet —
  "update" contains "date", so `ZUPDATECOUNT` and `ZVALIDATED` would have read as timestamps.

- **Wire a single project folder, instead of every session on the Mac.** Settings ▸ Clients has a
  **Project folders** section: choose a folder, and Cupertino's servers are wired for that folder
  alone. Until now the app only offered `claude mcp add --scope user`, which is right for someone
  with three projects and wrong at ninety — measured on a real install, 12 of 93 tracked project
  directories had ever called a Cupertino tool, so 87% of sessions were carrying ~73 tool
  definitions they never used.

  A radio picks which file holds the entry. Both are read by Claude Code; only one is a file this
  app is willing to write.

  - **Your Claude Code config** adds it to `~/.claude.json` under the folder's path, leaving the
    folder untouched. The app will not write that file — it holds API credentials and running
    sessions write to it concurrently — so this hands over a command to paste, with the `cd`
    included, because local scope files the server under whatever directory the CLI ran from and a
    command pasted in the wrong terminal wires the wrong folder and reports success.
  - **A .mcp.json file** writes `.mcp.json` in the folder, where any Claude Code session opened
    there picks it up. That file is strict JSON with servers under `mcpServers`, the same shape as
    the four clients the app already writes, so it goes through the same merge, backup and atomic
    swap.

  The scope is a control next to the button rather than a preference in Settings: the choice is
  per-folder, and a global setting would be right for whichever kind of repo someone has more of
  and quietly wrong for the rest. The last choice is remembered, which is the part a preference
  would have bought.

### Fixed

- **Settings reported Full Disk Access as granted while every protected store was unreadable.**
  `Permissions.diskAccess()` walked the surface stores and returned `granted` on the first one it
  could open — and `Library/Application Support/AddressBook` opens without the grant, because it is
  gated by the Contacts TCC service, a different permission. So Contacts answered the question on
  behalf of Mail, Messages, Safari, Notes, Reminders and Calendar, and answered it wrongly. Measured
  with the grant absent: those six all denied, AddressBook readable, a green tick in Settings in the
  same second that `apple_mail_diagnostics` reported `fullDiskAccess: denied` and every mail lane
  fell back to Apple Events. The probe is now TCC's own database, which is present on every Mac and
  readable under exactly one condition. A permission row that lies is worse than no row: it sends
  someone looking for the fault everywhere except where it is.
- **The Settings item and its ⌘, were missing from the app menu.** Not because inserting them
  failed — the insertion succeeded at launch, with no error logged — but because SwiftUI installs
  its own `NSApp.mainMenu` after the delegate returns, and builds another whenever the activation
  policy flips, each replacement discarding what came before. Re-asserting the item on
  `didBecomeActive` and after every policy change did not help either: the rebuild lands after those
  hooks, so the race cannot be won by inserting more often. The item is now declared as a SwiftUI
  command, which makes it part of what gets rebuilt.
- **A composer failure could not say which permission was missing.** Filling a Mail reply goes
  through System Events, which sits behind two grants — Accessibility, and Automation to System
  Events, a separate grant from Automation to Mail. `prop()` swallows the exception either way, so
  both arrive as the same "no composer window" error, indistinguishable from Mail never having
  opened one. The old message named Accessibility outright; it was a guess with the other
  possibilities hidden, and it sent at least one investigation to re-grant a permission that was
  already in place. Diagnostics now reports the two separately, `-1743` (refused) is distinguished
  from `-1744` (never asked), and the reply and forward tools pre-flight the check rather than
  opening a window they cannot reach. A failed reply no longer leaves an empty composer on screen
  for someone to close by hand — every attempt used to add another — and one that opens and cannot
  be filled is closed again, unless something landed in it that could not be read back, which is
  left alone because discarding that would destroy the text with no undo.
- **A green Accessibility row in Settings while every reply failed.** Diagnostics asked
  `AXIsProcessTrusted`, which answers for an identity, and an identity turned out to be ambiguous:
  `tccutil reset Accessibility io.mgcrea.cupertino` reported clearing **four** separate entries on
  one machine — an installed copy, a development build and earlier reinstalls each leaving their
  own row, all shown as a single "Cupertino" in the pane. The app's check matched one and the
  checks made on its behalf matched another, so granting it again only ever added a fifth.
  Attribution was never at fault; `launchctl procinfo` puts the responsible pid of each server at
  the app, as designed. Diagnostics now reports `composerUiRead` — whether Mail's windows could
  actually be named — beside the flag, and that is the line to believe when the two disagree. The
  cure is to clear the identifier and grant once, from the bundle that is running.
- **The website's surface tool lists and captions had drifted from the shipped counts.**

### Internal

- A Stickies probe and a hand-written RTF-to-text reader under `scripts/`, exploring a surface that
  does not ship yet: RTFD attachments render as U+FFFC rather than being dropped, and the colour
  palette is read from the app's own asset catalogue instead of being guessed at.
- `pnpm version:sync` and `pnpm version:check`, so the eleven copies of the version can be
  propagated and gated without going through `make`.
- The calendar availability fixture no longer hangs past 10s in CI.

## [1.3.0] - 2026-08-26

Two new mutations for Mail (a mailbox, and a rewrite of an unsent draft) and one for Messages
(saving an attachment), plus Calendar's first read of the negative space between events. Every
server also exposes prompts and resources now, not only tools — see
[docs/prompts-and-resources.md](docs/prompts-and-resources.md).

### Added

- **Calendar answers "when am I free".** `apple_calendar_find_availability` returns the gaps between
  events, inside working hours, long enough to hold a meeting of a given length. It is not
  `list_events` with arithmetic bolted on: it returns the COMPLEMENT of what it read, so every
  shortfall that merely under-informs a listing instead invents a slot that is already booked. The
  busy set is complete or there is no answer — a saturated scan, a store that expands no repeating
  events, and a window past the occurrence cache's edge each return `degraded: true` with a reason
  rather than a short list. An empty `slots` means booked; `degraded` means unknown, and the two are
  never the same value. Declined and cancelled events do not block time; all-day events do not
  either, but they are reported next to the slots so a holiday is visible before it is booked over.
  Working hours default to 09:00–18:00 on weekdays and are set by `APPLE_CALENDAR_WORKDAY_START`,
  `APPLE_CALENDAR_WORKDAY_END` and `APPLE_CALENDAR_WORKDAYS`.
- **Messages can save an attachment.** `apple_messages_save_attachment` copies a photo, video, PDF or
  voice memo out of a conversation. Mail and Notes have had this since 1.0; Messages listed
  attachments and then left you with no way to get one. Write-gated like the other two, because it
  puts a file on the user's disk — it sends no Apple Event and changes nothing in Messages, so the
  claim that writes-off means no Automation grant still holds. Attachments now carry an `id` (the
  attachment's guid, never its reusable ROWID) on `apple_messages_get_message`. An attachment iCloud
  has offloaded is reported as offloaded rather than as a failure.
- **Every server now exposes prompts and resources, not just tools.** Three resources per surface:
  `cupertino://<surface>/guide` is the operating manual and is STATIC, so it still reads on a server
  whose every grant is denied — which is exactly when it is worth reading;
  `cupertino://<surface>/diagnostics` serves the diagnostics tool's own payload, addressable without
  spending a call and before the confusing answer rather than after it; and
  `cupertino://<surface>/inventory` holds the accounts, mailboxes, folders, lists or calendars that
  every other tool takes as an argument. Contacts, Messages and Safari register only the first two —
  a contact is reached by searching and never by naming its store, chats are unbounded, and history,
  tabs and the Reading List are three queries rather than three folders. A resource read that fails
  returns `degraded` DATA rather than a JSON-RPC error, because a protocol error would delete the
  diagnostics report at the one moment anyone wants it. The scheme is `cupertino://` and not
  `apple://`: a URI scheme is a namespace claim, and taking Apple's would read as the affiliation
  the README disclaims.
- **Thirteen workflow prompts, one to three per surface.** They hold what no tool description can:
  not what a call does, but what order the calls go in. `apple_mail_triage` searches instead of
  paging; `apple_mail_draft_reply` reads the thread first and fills the body, because
  `reply_to_message` without one leaves an EMPTY draft that must never be reported as a written
  reply; `apple_reminders_capture_action_items` searches before creating, because nothing on that
  surface deduplicates; `apple_calendar_schedule` says out loud that nobody was invited, since this
  server has no `attendees` parameter anywhere on purpose; `apple_contacts_who_is` refuses to guess
  between ambiguous matches; `apple_messages_send` confirms the handle before an action with no
  undo, and treats `reconciliation: "pending"` as SENT rather than as something to retry. Each
  prompt embeds its surface guide, so a host expanding one hands the model the reference with the
  task. Write-gated prompts follow the write tools exactly — with writes off they are not refused,
  they are not registered.
- **Mail can rewrite an unsent draft.** `apple_mail_update_draft` replaces a saved draft's body.
  Mail offers no way to edit one — `message.content` is read-only and the dictionary has no `open`
  and no `edit` command — so the tool recreates the draft and deletes the original only once the
  replacement is confirmed present in Drafts, never the other way round. It refuses rather than
  doing damage: a reply or forward draft (recreating it would drop `In-Reply-To` and silently start
  a new thread), a draft carrying attachments (they cannot be re-attached), and anything outside the
  Drafts mailbox (deleting a sent message and writing a lookalike is not editing). In every refusal
  the original is untouched. The dictionary evidence behind all of this is now written down in
  [docs/mail-compose.md](docs/mail-compose.md), including that `outgoing message.html content` is
  documented by Apple as "Does nothing at all (deprecated)" — a write-only property that accepts
  every assignment and does nothing, which is the first thing anyone tries. Two further findings
  came from probing a live Mail and contradict the dictionary outright:
  `account.draftsMailbox` is declared readable and raises "Can't get object." on every account
  (iCloud, IMAP, Exchange), so the Drafts mailbox is discovered through the unified All Drafts
  mailbox instead of trusting the documented property; and a freshly saved draft's row id is
  rewritten by sync within seconds, killing any reference held across it, so the original is
  refetched by id immediately before deletion. `save()` itself works and lands in under 400 ms.
- **`APPLE_<SURFACE>_EXPOSE_PROMPTS` turns the prompts and resources off**, defaulting to ON — the
  opposite of `ALLOW_WRITES`, and deliberately. That one is a safety invariant; this is a cost knob
  in the family of `MAX_RESULTS`, and modelling it on the write gate would muddy the gate that
  matters. Measured across all seven servers with writes on, the prompt and resource listings come
  to ~3.4k tokens against ~18.5k for the tool definitions — about 18% on top of a bill tools
  dominate either way, with resource contents costing nothing until something reads one. One flag
  covers both, because a prompt embeds its surface guide and prompts without resources would name a
  `cupertino://…/guide` that nothing serves. With it off the capability is never declared, so a
  client asking gets "method not found" rather than an empty list. `diagnostics` reports the flag on
  every surface, since that tool is still registered when the resources are not.
- **The app shows each surface's live tool, prompt and resource catalog.** A Capabilities card on
  the surface detail pane spawns that surface's server and asks it directly — `initialize`,
  `tools/list`, `prompts/list`, `resources/list` — rather than keeping a hand-written copy that could
  drift from the servers it describes. Cached per surface AND per write setting, so flipping Allow
  writes re-probes instead of showing a stale list: that is the point, because this is the only place
  the app's long-standing claim that writes-off means the mutating tools (and now the prompts that end
  in one) are never registered rather than refused is actually demonstrated, on screen, live.
- **Mail can create a mailbox.** `apple_mail_create_mailbox` makes the folder that
  `apple_mail_move_messages` needs to move into — nested with `/`, or local under On My Mac when no
  account is named. Calling it for a name that already exists does nothing and says so, so it is
  safe to call before a move. On a server account it creates the folder ON THE SERVER, which syncs
  to every device; the tool's description says so and it takes `confirm`.

### Fixed

- **The Activity window under-reported what an agent did.** `RequestObserver` named the tool behind
  a `tools/call` and counted it, but let `prompts/get` and `resources/read` fall through as bare
  method names that counted as nothing — so expanding a write workflow like `apple_mail_draft_reply`
  logged less than a single read. Both now log what they reached for, and both count. The footer
  under the log grew to match ("Tool, prompt and resource names only — never arguments, message
  contents or results"): it is load-bearing rather than decoration, and the alternative to growing
  it was leaving it false.
- **The host stopped answering after about 64 sessions, silently.** `ServerHost` ran every blocking
  part of a session — the two pumps, the stderr drain, and the `group.wait()` that outlives them —
  on libdispatch's global queues, which are a bounded pool of roughly 64 threads per QoS. A blocked
  thread is not an available one, so sessions consumed the pool rather than sharing it, and past the
  limit newly submitted blocks were never scheduled at all. The block that never ran was
  `serve(client)`: `accept` kept succeeding, so every new bridge completed its `connect`, wrote its
  handshake, and then waited forever on a reply from a function that had not started. Nothing logged
  an error, because from the host's side nothing had failed. Measured on a host up three days: 68
  threads parked in `_dispatch_group_wait_slow`, `acceptLoop` healthy and blocked in `accept`, 68
  server processes still alive because their pumps had never run to hand them an EOF, 955 open
  descriptors, and a probe getting zero bytes back in eight seconds from a socket that accepted it
  in two. Pumps, drains and sessions now each get a thread of their own, and the stderr drain is no
  longer a member of the group that gates teardown — logging is not plumbing, and a group member
  that only ends when the child exits makes every teardown hostage to the child agreeing to go.
- **A wedged host produced immortal bridges instead of an error.** `cupertino-bridge` waited on the
  handshake reply with no deadline and nothing watching stdin, so a host that accepted but never
  answered left the relay alive indefinitely — 67 of them parented to launchd, each still pinning a
  session's descriptors and threads on the app side, which fed the condition that caused it. The
  handshake now has a 15s `SO_RCVTIMEO` and says what it means, and the relay ends when _either_
  direction closes: previously only Cupertino hanging up could end it, so a host that quit was never
  reason enough for the bridge to stop.

- **Four tools returned their payload wrapped twice.** `wrap()` JSON-encodes whatever its body
  returns, and `apple_messages_get_message`, `apple_contacts_get_contact`,
  `apple_contacts_create_contact` and `apple_contacts_update_contact` had bodies that returned
  `ok(…)` themselves — so the text a client received was a serialised tool result with the real
  answer one decode further in. The same mistake swallowed `fail()`: a ref that no longer resolved
  came back as a SUCCESSFUL call carrying `isError` as data. All four now use `wrapResult()`.
  Nothing caught it because every assertion read a field off the parsed text and got `undefined`,
  which reads as "absent" rather than "wrapped twice"; there are now tests on the envelope itself.

## [1.2.2] - 2026-08-24

Three fixes to how the app survives things going wrong around it.

### Fixed

- **The menu bar stops responding.** `StatusModel.refresh()` asked TCC about every Apple Events
  surface synchronously, and SwiftUI runs `refresh()` inside a layout pass.
  `AEDeterminePermissionToAutomateTarget` does not prompt when told not to, but not prompting is not
  the same as not blocking: it is a synchronous IPC and can park on a semaphore indefinitely.
  Measured on 1.2.1 build 192 — two samples 60 seconds apart with the same stack, 2396 of 2396
  samples, 11 seconds of CPU across 11 hours. The run loop never came back, so clicks did nothing
  and no bridge could finish a handshake. The permission read now happens off the main thread and
  publishes back, so a stalled answer leaves the previous glyph on screen instead of freezing the
  app.
- **A bridge could abort while reporting a broken pipe.** `warn` wrote through
  `-[NSFileHandle writeData:]`, which reports a failed write by raising an Objective-C exception
  rather than returning an error — and Swift cannot catch it. An MCP host that exits closes stdout,
  the socket and stderr together, so the run that most needed a diagnostic was exactly the run where
  emitting it killed the relay. `warn` and `hostLog` now use `write(2)` and drop the line rather
  than the process.
- **Two copies of Cupertino no longer fight over the socket.** `openSocket` unlinked the socket path
  unconditionally before binding. That clears a stale entry after a crash, and it also evicts a live
  one: with a checkout's Debug build and the installed app both reachable from MCP config, whichever
  started last took the path silently and left the other accepting connections nobody could reach —
  no error anywhere, and a menu bar that looked healthy. The host now connects to the path first. An
  answer means another copy is serving and this one refuses with a message that names the situation;
  no answer means the entry really is stale and it is cleared as before.

## [1.2.1] - 2026-08-23

A packaging fix: the MCP servers inside the app bundle now start.

### Fixed

- **The bundled servers start.** `@mgcrea/mcp-apple-core` resolves through its `exports` to
  `dist/index.js`, which the release job never built — and an unresolvable specifier is not an
  error to rolldown, it is an external one. It said `Module not found, treating it as an external
dependency`, externalised the import and exited 0. The bare specifier then landed in a bundle
  that carries no `node_modules`, so a surface could raise `ERR_MODULE_NOT_FOUND` on startup and
  the MCP host would sit on `Connecting…` until it timed out. `make servers` now builds the
  workspace packages it inlines rather than assuming something else already did.

### Added

- **`scripts/verify-servers.sh`.** Signing, notarisation and the network audit all describe the
  bundle; none of them runs it. This asserts that no server imports a specifier the bundle does
  not contain, then spawns each server under the runtime shipped beside it and makes it answer
  `initialize`. It runs in `make servers` (static half, no runtime needed), before signing in
  `make bundle`, and against the built artifact in CI. Point it at a `.app` you downloaded and it
  answers the same question CI asked.

## [1.2.0] - 2026-08-22

Two new surfaces, taking Cupertino from five Apple apps to seven. Both ship inside the bundle;
the single Full Disk Access grant and the write toggles work exactly as they already did.

### Added

- **Safari.** History, live tabs and the Reading List, read-only — there is no write tool in this
  surface at all, so the Writes toggle does not appear for it. Measured against a captured schema
  fixture rather than assumed: the tab/history join rate and the Reading List counts in
  `docs/safari.md` come from that run.
- **Messages.** Chats, messages and search, plus a `send` gated behind the Messages write toggle
  like every other write in the app.

  Worth knowing why it is shaped this way: Messages has no Apple Events read path. Every read
  through the scripting dictionary fails, and it answers _"Application isn't running"_ even while
  it is running, because it is a windowless background process that declines to wake for a script.
  So reads go through the file lane and Apple Events is a write lane and nothing else. `send` picks
  its target by chat guid from `list_chats`, since Messages will not enumerate participants for a
  script, and then finds the sent row afterwards, because Apple Events hands back no identifier for
  what it just sent. About 3% of messages keep their text only in an archived `NSArchiver` blob
  that SQL cannot reach; this server decodes it rather than returning an empty body.

### Fixed

- **Allow… on a surface whose app is closed.** The button re-ran the same call and wrote back the
  same state, so it did nothing, twice. `AEDeterminePermissionToAutomateTarget` does not launch its
  target even when asked to prompt — measured on macOS 26.6, `askUserIfNeeded: true` still returns
  `procNotFound` while the app is closed. Cupertino now opens the target without activating it,
  polls until TCC can answer, then asks: 53ms on a closed Contacts.app in testing.

  This was unreachable for as long as every surface was an app people leave open, which is why
  Contacts is what exposed it — it sits closed on most Macs, so "not running" is that surface's
  normal state rather than an edge case. Button labels and destinations now come from one place, so
  the popover, the Settings pane and the surface detail cannot drift apart; the Settings pane also
  gains a real control where it previously fell through to an icon with nothing to click.

### Shipped in 1.1.0, not written down

Present in the 1.1.0 build and missing from its notes, recorded here so they are not lost. If you
are on 1.1.0 you already have these.

- The menu bar glyph now lights when a client is connected, so the icon itself says whether
  anything is talking to Cupertino right now. The main window's footer gained a live client count.
- Surfaces that only read no longer show a permanently-pending Automation prompt or a Writes toggle
  that gates nothing; they say _"not needed — this surface reads only"_ instead.
- Cupertino has its own accent color rather than following whatever accent System Settings happens
  to be set to.
- A window someone had resized by hand came back the wrong size, because SwiftUI re-applied its own
  fitted width on a layout pass landing after the window was already shown. A size you chose now
  wins.

### Internal

- Local builds derive `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` from the nearest `app-v*`
  tag and the commit count, the same way CI does. A `make install` app used to inherit the pbxproj
  default and call itself 1.0 — below the appcast's build number, so Sparkle offered a developer
  their own build as an update.

## [1.1.0] - 2026-08-22

### Added

- **Updates.** Cupertino can now check for updates and install them. 1.0.0 shipped with no way to
  reach the people running it, which for an app holding Full Disk Access means a security fix that
  never arrives — and it means a refunded licence key keeps working, since the revocation list is
  baked in at build time and only lands when someone updates.
- A consent card, asked once, and an **Updates** section in Settings › General with a Check Now
  button.

### Changed

- **The network claim.** Cupertino used to make no network connections at all, and that sentence was
  on the front page. It is now: _makes one network connection, and only if you ask for it._ Said
  plainly, because people bought 1.0.0 on the stronger version — the app gained a network
  capability, and the honest thing is to say so rather than to quietly reword a page.

  What has not changed: automatic checks are **off** in the shipped bundle and stay off until you
  answer the card or press Check Now; nothing is even constructed until then; the check reads one
  file and sends no identifier with it, not your licence key and not a machine id; updates never
  install without somebody clicking Install; and the licence is still verified entirely offline.

  `scripts/audit-network.sh` now checks the exception rather than being weakened around it. It
  discovers every binary in the bundle instead of naming two by hand, allows Sparkle a specific list
  of symbols and fails on anything beyond it, and asserts against the shipped `Info.plist` that
  automatic checks are off. Worth knowing why: a Sparkle-linked app passes a naive symbol audit,
  because `URLSession` is named inside the framework and never in the app binary. Run unchanged, the
  old script would have called this app network-free.

### Note for 1.0.0 users

1.0.0 has no updater in it, so it cannot pull this one down. Updating to 1.1.0 is a manual
download this once — after that the mechanism is there. `brew upgrade --cask cupertino` also works.

## [1.0.0] - 2026-08-22

First signed release of `Cupertino.app`. The `@mgcrea/mcp-apple-*` packages are not on npm yet —
the servers ship inside the bundle, and a host that would rather run them directly can build them
from source.

### Added

- Mail, Notes and Reminders MCP servers — 41 tools total, reads always registered and writes
  invisible unless enabled.
- `packages/core` — the shared osascript boundary, TCC-aware error taxonomy, read-only SQLite
  ladder and stdio server runner.
- `Cupertino.app` — a menu bar app holding one Full Disk Access grant on behalf of every server,
  with `cupertino-bridge` relaying stdio to a per-user unix socket.
- `scripts/audit-network.sh`, gating the "no network connections" claim in CI and runnable by
  anyone against the `.app` they downloaded.
- Phase-0 probes for Messages, Calendar and Safari.
- `LICENSE` (MIT, `packages/*`) and `apps/apple/LICENSE` (source-available), plus `apps/apple/EULA`
  and the succession commitments in `docs/succession.md` that it incorporates by reference.
- Offline licence keys — Ed25519, verified locally against a public key compiled into the app, with
  no activation server and no phone-home. The relay refuses without a key or an open trial window;
  `allowWrites` is untouched in every state, because writes are a safety control and never the
  paywall.
- A 30-minute trial, started by hand from the licence pane or the menu bar and never armed on its
  own. Every surface at full function, with the write toggles behaving exactly as they will after
  paying — it answers whether Cupertino works against your own mail, which is a different question
  from whether it is worth the money and is asked first. The deadline is held in memory and never
  written to disk, so quitting and reopening starts another one and nothing pretends otherwise.
  When the window closes the servers it started are stopped: an MCP host opens one stdio connection
  and holds it for the life of the editor, so refusing only new connections would have handed out a
  half hour that really expired whenever somebody next quit their editor.
- `apps/api` — a Cloudflare Worker turning a Stripe payment into a key, storing which key went to
  whom in D1, and emailing it. Refunds and lost disputes revoke; a won dispute restores.
- `make revocations` — regenerates the revocation list baked into each build. Revocation lands at
  build time because the app is not allowed to ask anyone anything at run time.
- Client wiring beyond Claude — one-click config for Claude Desktop, Cursor, LM Studio and
  Windsurf, and a copyable command for Claude Code, Visual Studio Code and Codex. The split is not
  about popularity: the app merges only into strict JSON it can rewrite without destroying
  something, and hands over a line to paste for JSONC, TOML, and the one file running sessions
  write to concurrently. Claude Code also gained a status of its own, read-only — it is how a
  config left behind by a new surface becomes visible instead of silently incomplete.
- `make wiring-check` — a standalone `swiftc` gate over `ClientWiringMerge`, asserting that a merge
  keeps every unrelated key, leaves a recoverable backup, migrates a legacy `apple-*` entry only
  when this app wrote it, and cannot leave a truncated config or a stray temp file.

[unreleased]: https://github.com/mgcrea/cupertino/compare/app-v1.48.0...HEAD
[1.48.0]: https://github.com/mgcrea/cupertino/compare/app-v1.47.0...app-v1.48.0
[1.47.0]: https://github.com/mgcrea/cupertino/compare/app-v1.46.1...app-v1.47.0
[1.46.1]: https://github.com/mgcrea/cupertino/compare/app-v1.46.0...app-v1.46.1
[1.46.0]: https://github.com/mgcrea/cupertino/compare/app-v1.45.1...app-v1.46.0
[1.45.1]: https://github.com/mgcrea/cupertino/compare/app-v1.45.0...app-v1.45.1
[1.45.0]: https://github.com/mgcrea/cupertino/compare/app-v1.44.1...app-v1.45.0
[1.44.1]: https://github.com/mgcrea/cupertino/compare/app-v1.44.0...app-v1.44.1
[1.44.0]: https://github.com/mgcrea/cupertino/compare/app-v1.43.0...app-v1.44.0
[1.43.0]: https://github.com/mgcrea/cupertino/compare/app-v1.42.0...app-v1.43.0
[1.42.0]: https://github.com/mgcrea/cupertino/compare/app-v1.41.0...app-v1.42.0
[1.41.0]: https://github.com/mgcrea/cupertino/compare/app-v1.40.0...app-v1.41.0
[1.40.0]: https://github.com/mgcrea/cupertino/compare/app-v1.39.0...app-v1.40.0
[1.39.0]: https://github.com/mgcrea/cupertino/compare/app-v1.38.0...app-v1.39.0
[1.38.0]: https://github.com/mgcrea/cupertino/compare/app-v1.37.1...app-v1.38.0
[1.37.1]: https://github.com/mgcrea/cupertino/compare/app-v1.37.0...app-v1.37.1
[1.37.0]: https://github.com/mgcrea/cupertino/compare/app-v1.36.2...app-v1.37.0
[1.36.2]: https://github.com/mgcrea/cupertino/compare/app-v1.36.1...app-v1.36.2
[1.36.1]: https://github.com/mgcrea/cupertino/compare/app-v1.36.0...app-v1.36.1
[1.36.0]: https://github.com/mgcrea/cupertino/compare/app-v1.35.0...app-v1.36.0
[1.35.0]: https://github.com/mgcrea/cupertino/compare/app-v1.34.0...app-v1.35.0
[1.34.0]: https://github.com/mgcrea/cupertino/compare/app-v1.33.0...app-v1.34.0
[1.33.0]: https://github.com/mgcrea/cupertino/compare/app-v1.32.0...app-v1.33.0
[1.32.0]: https://github.com/mgcrea/cupertino/compare/app-v1.31.0...app-v1.32.0
[1.31.0]: https://github.com/mgcrea/cupertino/compare/app-v1.30.0...app-v1.31.0
[1.30.0]: https://github.com/mgcrea/cupertino/compare/app-v1.29.1...app-v1.30.0
[1.29.1]: https://github.com/mgcrea/cupertino/compare/app-v1.29.0...app-v1.29.1
[1.29.0]: https://github.com/mgcrea/cupertino/compare/app-v1.28.1...app-v1.29.0
[1.28.1]: https://github.com/mgcrea/cupertino/compare/app-v1.28.0...app-v1.28.1
[1.28.0]: https://github.com/mgcrea/cupertino/compare/app-v1.27.0...app-v1.28.0
[1.27.0]: https://github.com/mgcrea/cupertino/compare/app-v1.26.0...app-v1.27.0
[1.26.0]: https://github.com/mgcrea/cupertino/compare/app-v1.25.0...app-v1.26.0
[1.25.0]: https://github.com/mgcrea/cupertino/compare/app-v1.24.1...app-v1.25.0
[1.24.1]: https://github.com/mgcrea/cupertino/compare/app-v1.24.0...app-v1.24.1
[1.24.0]: https://github.com/mgcrea/cupertino/compare/app-v1.23.0...app-v1.24.0
[1.23.0]: https://github.com/mgcrea/cupertino/compare/app-v1.22.1...app-v1.23.0
[1.22.1]: https://github.com/mgcrea/cupertino/compare/app-v1.22.0...app-v1.22.1
[1.22.0]: https://github.com/mgcrea/cupertino/compare/app-v1.21.1...app-v1.22.0
[1.21.1]: https://github.com/mgcrea/cupertino/compare/app-v1.21.0...app-v1.21.1
[1.21.0]: https://github.com/mgcrea/cupertino/compare/app-v1.20.1...app-v1.21.0
[1.20.1]: https://github.com/mgcrea/cupertino/compare/app-v1.20.0...app-v1.20.1
[1.20.0]: https://github.com/mgcrea/cupertino/compare/app-v1.19.1...app-v1.20.0
[1.19.1]: https://github.com/mgcrea/cupertino/compare/app-v1.19.0...app-v1.19.1
[1.19.0]: https://github.com/mgcrea/cupertino/compare/app-v1.18.0...app-v1.19.0
[1.18.0]: https://github.com/mgcrea/cupertino/compare/app-v1.17.0...app-v1.18.0
[1.17.0]: https://github.com/mgcrea/cupertino/compare/app-v1.16.0...app-v1.17.0
[1.16.0]: https://github.com/mgcrea/cupertino/compare/app-v1.15.0...app-v1.16.0
[1.15.0]: https://github.com/mgcrea/cupertino/compare/app-v1.14.0...app-v1.15.0
[1.14.0]: https://github.com/mgcrea/cupertino/compare/app-v1.13.0...app-v1.14.0
[1.13.0]: https://github.com/mgcrea/cupertino/compare/app-v1.12.0...app-v1.13.0
[1.12.0]: https://github.com/mgcrea/cupertino/compare/app-v1.11.0...app-v1.12.0
[1.11.0]: https://github.com/mgcrea/cupertino/compare/app-v1.10.0...app-v1.11.0
[1.10.0]: https://github.com/mgcrea/cupertino/compare/app-v1.9.0...app-v1.10.0
[1.9.0]: https://github.com/mgcrea/cupertino/compare/app-v1.8.0...app-v1.9.0
[1.8.0]: https://github.com/mgcrea/cupertino/compare/app-v1.7.0...app-v1.8.0
[1.7.0]: https://github.com/mgcrea/cupertino/compare/app-v1.6.0...app-v1.7.0
[1.6.0]: https://github.com/mgcrea/cupertino/compare/app-v1.5.0...app-v1.6.0
[1.5.0]: https://github.com/mgcrea/cupertino/compare/app-v1.4.0...app-v1.5.0
[1.4.0]: https://github.com/mgcrea/cupertino/compare/app-v1.3.1...app-v1.4.0
[1.3.1]: https://github.com/mgcrea/cupertino/compare/app-v1.3.0...app-v1.3.1
[1.3.0]: https://github.com/mgcrea/cupertino/compare/app-v1.2.2...app-v1.3.0
[1.2.2]: https://github.com/mgcrea/cupertino/compare/app-v1.2.1...app-v1.2.2
[1.2.1]: https://github.com/mgcrea/cupertino/compare/app-v1.2.0...app-v1.2.1
[1.2.0]: https://github.com/mgcrea/cupertino/compare/app-v1.1.0...app-v1.2.0
[1.1.0]: https://github.com/mgcrea/cupertino/compare/app-v1.0.0...app-v1.1.0
[1.0.0]: https://github.com/mgcrea/cupertino/releases/tag/app-v1.0.0
