/**
 * The shipped surfaces, their tool names, and which of them the write
 * gate hides.
 *
 * These lists are transcribed from `packages/<surface>/src/tools/index.ts`, and the
 * split is the site's central claim: with `allowWrites` off the mutating tools
 * are never registered, so the host is never told they exist. Getting a name
 * wrong here is a claim the servers do not honour — check the tree, not the
 * README, which has drifted before.
 *
 * NOTE: promoting a surface into this list is still a commercial act, though no
 * longer a pricing one. It USED to be: the retired ladder tied a price rise to
 * each surface shipping, and this note was the reminder. The price is flat for
 * the whole 1.x line now — Screen, Sound and Desktop all landed inside it — so
 * what listing a surface commits to is SUPPORT rather than a rung: it is a
 * promise the thing works, at a price already paid.
 *
 * A surface belongs here once it has both halves of the read/write split the
 * write gate draws, and not before.
 */

export interface Surface {
  /** Anchor id and display key. */
  // <generated:surfaces> generated from surfaces.json by `make surfaces` — do not edit by hand
  id:
    | "mail"
    | "notes"
    | "reminders"
    | "calendar"
    | "contacts"
    | "messages"
    | "safari"
    | "maps"
    | "voice-memos"
    | "screen"
    | "sound"
    | "desktop"
    | "simulator"
    | "shell";
  // </generated:surfaces>
  name: string;
  pkg: string;
  /** Always registered. */
  read: readonly string[];
  /** Registered only when `*_ALLOW_WRITES` is true. */
  write: readonly string[];
  /**
   * Reads registered only when their OWN flag is set — not `allowWrites`.
   *
   * A third column rather than a line in `read`, because `read` means "always
   * registered" and that is the site's claim about it. A tool that appears only
   * under `APPLE_MESSAGES_ALLOW_CODES` is not always registered, and listing it
   * as though it were would be exactly the kind of unhonoured claim the header
   * above warns about.
   */
  gated?: readonly { name: string; env: string; why: string }[];
  /** The one-line reason this surface exists. */
  pitch: string;
  /** What it can still do with no Full Disk Access at all. */
  withoutGrant: string;
}

/**
 * Which surfaces broker an APP and which broker the system.
 *
 * Generated, unlike the entries below, and that split is deliberate: the tool
 * names are transcribed and checked against the tree because the manifest does
 * not know them, but this it does know, and a card filed under the wrong heading
 * is a claim about what a licence gets you.
 *
 * The difference is total rather than cosmetic. An app surface ships ON, shares
 * one Full Disk Access grant with the others, and is also an npm package that
 * runs without Cupertino at all. A capability ships OFF, needs its own TCC
 * grant — Screen Recording, Microphone, Accessibility, one each — and can never
 * be an npm package, because the grant lives in the app and a published package
 * would hold nothing.
 *
 * Simulator is the app that breaks the first half of that: it brokers one Apple
 * app but through Accessibility, so it ships OFF and has no package, for the
 * capability's reasons. The heading counts it as an app because it is one.
 */
// <generated:kind> generated from surfaces.json by `make surfaces` — do not edit by hand
export const KIND: Record<Surface["id"], "app" | "capability"> = {
  mail: "app",
  notes: "app",
  reminders: "app",
  calendar: "app",
  contacts: "app",
  messages: "app",
  safari: "app",
  maps: "app",
  "voice-memos": "app",
  screen: "capability",
  sound: "capability",
  desktop: "capability",
  simulator: "app",
  shell: "capability",
};

export const USES_APPLE_EVENTS: Record<Surface["id"], boolean> = {
  mail: true,
  notes: true,
  reminders: true,
  calendar: true,
  contacts: true,
  messages: true,
  safari: true,
  maps: false,
  "voice-memos": false,
  screen: false,
  sound: false,
  desktop: false,
  simulator: false,
  shell: false,
};

export const SUPPORTS_WRITES: Record<Surface["id"], boolean> = {
  mail: true,
  notes: true,
  reminders: true,
  calendar: true,
  contacts: true,
  messages: true,
  safari: true,
  maps: true,
  "voice-memos": true,
  screen: false,
  sound: true,
  desktop: true,
  simulator: true,
  shell: false,
};
// </generated:kind>

export const isCapability = (s: Surface) => KIND[s.id] === "capability";

export const SURFACES: readonly Surface[] = [
  {
    id: "mail",
    name: "Mail",
    pkg: "@mgcrea/mcp-apple-mail",
    read: [
      "apple_mail_search_messages",
      "apple_mail_list_messages",
      "apple_mail_list_open_drafts",
      "apple_mail_count_messages",
      "apple_mail_query",
      "apple_mail_get_thread",
      "apple_mail_get_message",
      "apple_mail_get_message_source",
      "apple_mail_list_attachments",
      "apple_mail_list_accounts",
      "apple_mail_list_mailboxes",
      "apple_mail_diagnostics",
    ],
    write: [
      "apple_mail_send_message",
      "apple_mail_reply_to_message",
      "apple_mail_forward_message",
      "apple_mail_update_draft",
      "apple_mail_set_message_flags",
      "apple_mail_move_messages",
      "apple_mail_create_mailbox",
      "apple_mail_delete_messages",
      "apple_mail_check_for_new_mail",
      "apple_mail_save_attachment",
    ],
    // Reads, gated on their own flag rather than the write gate: a watch runs a
    // file watcher unasked and decides whose mail may reach a session. Off by default.
    gated: [
      {
        name: "apple_mail_watch",
        env: "APPLE_MAIL_ALLOW_WATCHES",
        why: "Watches for new mail from chosen senders or domains. Off unless you turn it on.",
      },
      {
        name: "apple_mail_unwatch",
        env: "APPLE_MAIL_ALLOW_WATCHES",
        why: "Stops a watch. Off unless you turn it on.",
      },
    ],
    pitch:
      "The deep one. Search, read, threads, attachments and message source across accounts and mailboxes; ten mutating tools behind the write gate.",
    withoutGrant: "Accounts, mailboxes and writes only — search falls back to the 74-second path.",
  },
  {
    id: "notes",
    name: "Notes",
    pkg: "@mgcrea/mcp-apple-notes",
    read: [
      "apple_notes_list_notes",
      "apple_notes_search_notes",
      "apple_notes_get_note",
      "apple_notes_list_attachments",
      "apple_notes_list_accounts",
      "apple_notes_list_folders",
      "apple_notes_diagnostics",
    ],
    write: [
      "apple_notes_create_note",
      "apple_notes_update_note",
      "apple_notes_move_note",
      "apple_notes_delete_notes",
      "apple_notes_save_attachment",
      "apple_notes_add_attachment",
    ],
    pitch:
      "Search, read and attachments across every folder and account, with six mutating tools behind the write gate.",
    withoutGrant:
      "Fully usable below roughly 5k notes with no grant at all — only attachment bytes need it.",
  },
  {
    id: "reminders",
    name: "Reminders",
    pkg: "@mgcrea/mcp-apple-reminders",
    read: [
      "apple_reminders_list_reminders",
      "apple_reminders_search_reminders",
      "apple_reminders_get_reminder",
      "apple_reminders_list_lists",
      "apple_reminders_list_accounts",
      "apple_reminders_diagnostics",
    ],
    write: [
      "apple_reminders_create_reminder",
      "apple_reminders_update_reminder",
      "apple_reminders_complete_reminders",
      "apple_reminders_move_reminders",
      "apple_reminders_delete_reminders",
    ],
    pitch:
      "Lists, due dates and search across every account, with five mutating tools behind the write gate.",
    withoutGrant: "Workable over Apple Events — the file lane is what makes search scale.",
  },
  {
    id: "calendar",
    name: "Calendar",
    pkg: "@mgcrea/mcp-apple-calendar",
    read: [
      "apple_calendar_list_events",
      "apple_calendar_search_events",
      "apple_calendar_find_availability",
      "apple_calendar_get_event",
      "apple_calendar_list_calendars",
      "apple_calendar_list_accounts",
      "apple_calendar_diagnostics",
    ],
    write: [
      "apple_calendar_create_event",
      "apple_calendar_update_event",
      "apple_calendar_delete_events",
    ],
    pitch:
      "Ranges, search, free time between events, and repeating events expanded properly, with three mutating tools behind the write gate.",
    withoutGrant:
      "Nothing — the only surface with no Apple Events read path fast enough to be a fallback.",
  },
  {
    id: "contacts",
    name: "Contacts",
    pkg: "@mgcrea/mcp-apple-contacts",
    read: [
      "apple_contacts_resolve_handles",
      "apple_contacts_search_contacts",
      "apple_contacts_list_contacts",
      "apple_contacts_get_contact",
      "apple_contacts_diagnostics",
    ],
    // Two, not three. Contacts' scripting dictionary has no delete command of
    // any kind — make, add, remove and save are the whole list — and writes go
    // through Apple Events because the store is query_only, so there is no way
    // to honour a delete tool. See docs/contacts.md.
    write: ["apple_contacts_create_contact", "apple_contacts_update_contact"],
    pitch:
      "Turns a phone number into a name, and creates or edits a card. Reads need no Automation prompt at all; only the two write tools do.",
    withoutGrant:
      "Nothing — but it asks for the Contacts permission rather than the whole disk, and unlike Full Disk Access that one prompts.",
  },
  {
    id: "messages",
    name: "Messages",
    pkg: "@mgcrea/mcp-apple-messages",
    read: [
      "apple_messages_list_chats",
      "apple_messages_list_messages",
      "apple_messages_search_messages",
      "apple_messages_count_messages",
      "apple_messages_get_message",
      "apple_messages_diagnostics",
    ],
    // `sdef` lists three commands — send, login and logout — and the other two
    // would sign the user out of iMessage on every device they own, so send is
    // the only Apple Event this surface ever sends. `save_attachment` sits
    // behind the same gate but is not one of the three: it copies a file
    // already on disk and sends no Apple Event at all, so a surface that is
    // "nothing without a grant" everywhere else can still save an attachment
    // with Full Disk Access alone. There is no edit, delete, mark-as-read or
    // reaction verb to expose. See docs/messages.md.
    write: ["apple_messages_send_message", "apple_messages_save_attachment"],
    // A read, and still not in `read`. It is gated on its own flag because this
    // server already holds the conversation history and a sibling holds Mail —
    // between them the password-reset channel — so adding live authentication
    // codes is a change of tier rather than one more query. Off by default, and
    // orthogonal to the write gate in both directions. See docs/passwords.md
    // for why the Passwords app itself is unreachable and this is what ships
    // instead.
    gated: [
      {
        name: "apple_messages_find_codes",
        env: "APPLE_MESSAGES_ALLOW_CODES",
        why: "Extracts one-time 2FA codes from recent messages. Off unless you turn it on.",
      },
      // Reads, gated on their own flag rather than the write gate: a watch runs a
      // file watcher unasked and decides whose messages may reach a session. Off by default.
      {
        name: "apple_messages_watch",
        env: "APPLE_MESSAGES_ALLOW_WATCHES",
        why: "Watches for new messages from chosen handles or email domains. Off unless you turn it on.",
      },
      {
        name: "apple_messages_unwatch",
        env: "APPLE_MESSAGES_ALLOW_WATCHES",
        why: "Stops a watch. Off unless you turn it on.",
      },
    ],
    pitch:
      "Reads iMessage, SMS and RCS straight from chat.db — including the messages SQL cannot see — saves attachments, and sends, behind the write gate.",
    withoutGrant:
      "Nothing at all. Every read through Messages' own scripting interface fails, so this is the one surface with no second lane to degrade to.",
  },
  {
    id: "maps",
    name: "Maps",
    pkg: "@mgcrea/mcp-apple-maps",
    read: [
      "apple_maps_list_favorites",
      "apple_maps_list_collections",
      "apple_maps_list_collection_places",
      "apple_maps_list_unfiled_places",
      "apple_maps_list_recents",
      "apple_maps_search_places",
      "apple_maps_get_place",
      "apple_maps_diagnostics",
    ],
    // Maps has no scripting dictionary and no App Intents registered on macOS,
    // so all five writes go through Cupertino's store lane: the app saves each
    // into the CloudKit-mirrored Core Data store with Maps' own model. They are
    // registered only when Cupertino hosts the server; run from npm the package
    // only reads. The place record is never fabricated: Maps is asked to mint
    // one through the maps:// URL scheme and it is copied. The SQL and
    // Accessibility routes that came before were retired on 2026-11-11, after
    // the SQL inserts were watched never to mirror. See docs/maps.md.
    write: [
      "apple_maps_add_favorite",
      "apple_maps_remove_favorite",
      "apple_maps_save_place",
      "apple_maps_remove_saved_place",
      "apple_maps_add_place_to_guide",
    ],
    pitch:
      "The places you saved: favourites, Guides and recents, with real coordinates and addresses — including the ones filed in no Guide, which the app itself only shows in a union view. Behind the write gate, and only in Cupertino, pins and unpins places, saves and removes them, and files them into Guides, each saved through Maps' own data model the way a change made in the app is.",
    withoutGrant: "Nothing at all — Maps is not scriptable, so the grant is the only way in.",
  },
  {
    id: "voice-memos",
    name: "Voice Memos",
    pkg: "@mgcrea/mcp-apple-voice-memos",
    read: [
      "apple_voice_memos_list_folders",
      "apple_voice_memos_list_recordings",
      "apple_voice_memos_get_recording",
      "apple_voice_memos_search_recordings",
      "apple_voice_memos_diagnostics",
    ],
    // Voice Memos ships no scripting dictionary, and its App Intents can only be
    // run from Shortcuts. save_recording copies a recording's audio OUT, into an
    // export folder. The other five go through Cupertino's store lane: the app
    // saves each into the CloudKit-mirrored Core Data store with Voice Memos' own
    // model, so iCloud uploads it. They are registered only when Cupertino hosts
    // the server; run from npm the package never changes a recording. See
    // docs/voice-memos.md.
    write: [
      "apple_voice_memos_save_recording",
      "apple_voice_memos_rename_recording",
      "apple_voice_memos_move_recording",
      "apple_voice_memos_set_favorite",
      "apple_voice_memos_delete_recording",
      "apple_voice_memos_restore_recording",
    ],
    pitch:
      "Your recordings with their folders, favourites and Recently Deleted, and the transcript Apple made of each one, read straight out of the audio file with every segment's start and end, so a quote can be found again by listening. Search ignores case and accents. Recordings from before 2025 have none: Apple did not backfill. Behind the write gate, copies a recording's audio out for transcribing elsewhere, and in Cupertino renames, moves, favourites, deletes and restores recordings through Voice Memos' own data model, so the change reaches iCloud.",
    withoutGrant:
      "Nothing at all — the recordings sit in a protected container and Voice Memos is not scriptable, so the grant is the only way in.",
  },
  {
    id: "screen",
    name: "Screen",
    // No npm package, and not an oversight: this surface is served by the app
    // itself because ScreenCaptureKit is unreachable from node. A published
    // package could do nothing — the Screen Recording grant lives in the app.
    pkg: "—",
    read: ["apple_screen_list_targets", "apple_screen_diagnostics"],
    // Not a write in the mutating sense; it is gated because it puts a file on
    // disk and because pixels contain whatever the window was showing.
    write: [],
    gated: [
      {
        name: "apple_screen_capture_surface",
        env: "APPLE_SCREEN_ALLOW_CAPTURE",
        why: "Captures a surface app's window to a PNG. Off by default, and it supersedes the one-time-code gates — a Safari window renders a code whatever those say.",
      },
    ],
    pitch:
      "A picture of a window your assistant is already working with — Mail, Safari, Calendar — written to disk and handed back as a path. Only the apps Cupertino brokers: never an arbitrary app, window, display or region. Nothing is raised or focused, and a window sitting behind another app still captures its own content.",
    withoutGrant: "Nothing — Screen Recording is the only way in, and it takes effect on relaunch.",
  },
  {
    id: "sound",
    name: "Sound",
    // No npm package, for the same reason as Screen: CoreAudio, AVFoundation
    // and Speech are all unreachable from node, and switching the default audio
    // device has no command-line equivalent at all.
    pkg: "\u2014",
    // The only surface whose reads need NO permission of any kind. Devices and
    // volume answer on a Mac that has granted Cupertino nothing.
    read: ["apple_sound_list_devices", "apple_sound_get_volume", "apple_sound_diagnostics"],
    write: [
      "apple_sound_set_volume",
      "apple_sound_set_muted",
      "apple_sound_set_default_device",
      "apple_sound_speak",
    ],
    gated: [
      {
        name: "apple_sound_start_recording",
        env: "APPLE_SOUND_ALLOW_RECORDING",
        why: "Records from the microphone to a file. Off by default, needs the Microphone permission, and macOS shows its orange recording indicator \u2014 naming Cupertino \u2014 the whole time it runs.",
      },
      {
        name: "apple_sound_stop_recording",
        env: "APPLE_SOUND_ALLOW_RECORDING",
        why: "Finishes the recording and returns its path, size, duration and whether it was silent.",
      },
      {
        name: "apple_sound_recording_status",
        env: "APPLE_SOUND_ALLOW_RECORDING",
        why: "Whether a recording is running, read from the live recorder rather than from a cached flag.",
      },
    ],
    pitch:
      "Your Mac's speakers and microphone. List the audio devices, read and set the volume, mute, switch to your headphones \u2014 none of which needs any permission \u2014 and, behind a separate switch that is off by default, record a memo to a file. Recording is never hidden: macOS shows its orange indicator, naming Cupertino, for as long as it runs.",
    withoutGrant:
      "Devices, volume and mute all work with no grant at all. Only recording needs the Microphone permission.",
  },
  {
    id: "safari",
    name: "Safari",
    pkg: "@mgcrea/mcp-apple-safari",
    read: [
      "apple_safari_search_history",
      "apple_safari_get_page",
      "apple_safari_read_page",
      "apple_safari_list_tabs",
      "apple_safari_list_bookmarks",
      "apple_safari_list_reading_list",
      "apple_safari_page_elements",
      "apple_safari_wait_for",
      "apple_safari_diagnostics",
    ],
    // Two verbs that move a browser between pages and one that closes the
    // tabs an agent opened, and nothing among them that acts inside a page. There is deliberately no `do JavaScript` tool: it needs a
    // developer-menu toggle which is not a TCC grant and whose own state
    // cannot be read, so diagnostics could never say in advance whether it
    // would work — and Safari exposes no AXWebArea for page content either
    // (measured, macOS 26.6). So page content comes from the bundled Safari
    // extension, which Safari scopes per website, as the toggle is not.
    // The same reasoning is why these two accept http and https URLs only: a
    // javascript: URL would reach that verb through a navigation tool. See
    // docs/safari.md.
    write: [
      "apple_safari_open_url",
      "apple_safari_add_reading_list_item",
      "apple_safari_close_tabs",
      "apple_safari_click",
      "apple_safari_fill",
      "apple_safari_scroll",
      "apple_safari_submit",
      "apple_safari_key",
    ],
    // A read, and still not in `read`. The extension can see a 2FA code a page
    // is showing, so that goes behind its own flag rather than arriving with
    // the rest. Two things move together when it is on: this tool, for a code
    // rendered as TEXT where there is no field to enumerate, and the value of a
    // one-time-code FIELD in apple_safari_page_elements. A password or a card
    // number is withheld either way, whatever the setting says.
    //
    // Weaker than the Messages gate of the same name, and worth saying so:
    // apple_safari_read_page is ungated, so turning this off removes the
    // targeted read, not every byte of a page. See docs/passwords.md for why
    // the Passwords app itself is unreachable and this is what ships instead.
    gated: [
      {
        name: "apple_safari_find_codes",
        env: "APPLE_SAFARI_ALLOW_CODES",
        why: "Reads a one-time 2FA code from a page you have allowed the extension on. Off unless you turn it on.",
      },
      // Network capture is a read too, and a heavier one than a 2FA code: a
      // page's request and response bodies carry whatever its session carries,
      // and bodies are never redacted (no rule can tell which string in an
      // arbitrary body is a secret). So it gets its own switch, "Read network
      // traffic", and off means the three tools are not registered at all.
      // Reloading a tab to record from its first request, and saving a body to
      // a file, still need the write gate on top.
      {
        name: "apple_safari_network_record",
        env: "APPLE_SAFARI_ALLOW_NETWORK",
        why: "Starts or stops recording what an open page fetches, on a site you have allowed the extension on. Off unless you turn it on.",
      },
      {
        name: "apple_safari_network_list",
        env: "APPLE_SAFARI_ALLOW_NETWORK",
        why: "Lists the requests a recorded page made: URL, method, status, timing and size, never a body.",
      },
      {
        name: "apple_safari_network_get",
        env: "APPLE_SAFARI_ALLOW_NETWORK",
        why: "Reads one recorded request's headers and body, or saves a file out of it. Bodies are not redacted.",
      },
      // A site's cookies are the session itself, so this is gated twice: the
      // flag registers it, and a host list decides which sites it may read
      // (empty means none). Values never come back inline; saving named ones
      // to a 0600 file needs the write gate on top.
      {
        name: "apple_safari_cookies",
        env: "APPLE_SAFARI_ALLOW_COOKIES",
        why: "Lists a page's cookies, HttpOnly ones included, on sites you list in APPLE_SAFARI_COOKIE_HOSTS. Never returns a value; saves named ones to a private file for a local tool.",
      },
    ],
    pitch:
      "History, live tabs, the Reading List — and, through a Safari extension you enable per website, what a page actually says, plus clicking and typing on it. Opens a URL or saves one for later behind the write gate.",
    withoutGrant:
      "Live tabs and page contents — the only things in the whole bundle that work with no Full Disk Access at all. Tabs need an Automation grant; page contents need the extension, allowed per website.",
  },
  {
    id: "desktop",
    name: "Desktop",
    // No npm package, and the reason is sharper here than for Screen or Sound.
    // Accessibility attaches to the RESPONSIBLE GUI ANCESTOR, not to the binary
    // that calls it — measured: an unsigned script inherited the editor that
    // started the chain. A published package would therefore ask someone to
    // grant their editor the right to drive every application on the Mac, which
    // is the misattribution docs/alternatives.md names as the thing no
    // competitor solves.
    pkg: "\u2014",
    read: [
      "apple_desktop_list_apps",
      "apple_desktop_list_windows",
      "apple_desktop_ui_tree",
      "apple_desktop_expand",
      "apple_desktop_find_elements",
      "apple_desktop_wait_for",
      "apple_desktop_get_attribute",
      "apple_desktop_menu",
      "apple_desktop_user_activity",
      "apple_desktop_diagnostics",
    ],
    write: [
      "apple_desktop_press",
      "apple_desktop_press_menu",
      "apple_desktop_show_menu",
      "apple_desktop_select",
      "apple_desktop_set_value",
      "apple_desktop_click",
      "apple_desktop_hover",
      "apple_desktop_drag",
      "apple_desktop_scroll",
      "apple_desktop_type",
      "apple_desktop_key",
      "apple_desktop_focus",
      "apple_desktop_activate",
      "apple_desktop_launch",
      "apple_desktop_raise_window",
      "apple_desktop_set_window_frame",
      "apple_desktop_run",
      "apple_desktop_release",
    ],
    // `allowAnyApp` is deliberately NOT listed here. This column is for tools
    // registered only under their own flag, and the scope gate registers none:
    // it changes how far the same twenty-eight tools reach, never which of them
    // exist. Listing it would misdescribe both the gate and the column.
    pitch:
      "The lane for apps that have no other one. Reads a window as named, addressable controls rather than pixels, and behind the write gate, presses them. Scoped to the apps Cupertino brokers unless you widen it, which is the switch that lets it drive an app you are building.",
    withoutGrant:
      "Which apps are running, and nothing else. Accessibility is the grant that matters here rather than Full Disk Access, and every read past the app list refuses by name until it is given.",
  },
  {
    id: "simulator",
    name: "Simulator",
    // An app surface with no package, which no other app entry is. The lane
    // it brokers is Accessibility into Simulator.app, and that grant lands on
    // the responsible GUI ancestor — the same reason Desktop has none. What
    // needs no grant (boot, install, launch, screenshots, push) lives in
    // @mgcrea/mcp-ios-simulator and is deliberately not duplicated here.
    pkg: "\u2014",
    read: [
      "apple_simulator_list_devices",
      "apple_simulator_ui_tree",
      "apple_simulator_find_elements",
      "apple_simulator_diagnostics",
    ],
    write: [
      "apple_simulator_press",
      "apple_simulator_tap",
      "apple_simulator_swipe",
      "apple_simulator_type",
      "apple_simulator_key",
      "apple_simulator_press_button",
      "apple_simulator_set_pose",
      "apple_simulator_release",
    ],
    pitch:
      "An iOS Simulator is a Mac window, and Simulator.app bridges the simulated device's accessibility tree into it. This reads an iOS app's own controls as named, pressable elements in iOS points \u2014 the same coordinates the simctl-based tools use \u2014 and behind the write gate presses, taps, swipes and types, with no WebDriverAgent runner to keep alive. Scoped to the Simulator alone; no switch widens it.",
    withoutGrant:
      "Which simulators CoreSimulator knows and which are booted, read from its own plists. Everything on the device's screen needs Accessibility, and refuses by name until it is given.",
  },
  {
    id: "shell",
    name: "Shell",
    // No package, for the reason none of the capabilities has one, and more so:
    // the point of the surface is the grants the app holds, and the approval
    // window is drawn by the app. A package would run scripts with neither.
    pkg: "—",
    // `apple_shell_run` is not in `write`: Shell has no write switch, and the
    // surface's own switch, off until a confirming click, is its gate. Listed
    // under `write` it would read as something `*_ALLOW_WRITES` turns on.
    read: ["apple_shell_run", "apple_shell_diagnostics"],
    write: [],
    pitch:
      "Whatever the other surfaces have no tool for, as a script the agent writes and you read first. It runs in zsh, bash, python3, node, AppleScript or JXA as Cupertino's own child, so it holds every grant Cupertino holds. A window shows the whole script and the agent's reason, Don't run is the default, and only a click by hand on Run once runs it. Every request, refusals included, leaves a line in a run record that keeps a hash of the script, never its text or output.",
    withoutGrant:
      "Still runs, with whatever else Cupertino holds. A script just cannot open what Full Disk Access opens: the Mail, Messages and Safari stores among them.",
  },
] as const;

export const toolCount = (s: Surface) => s.read.length + s.write.length + (s.gated?.length ?? 0);
